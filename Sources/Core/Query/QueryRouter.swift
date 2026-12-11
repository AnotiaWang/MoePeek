import Foundation
import NaturalLanguage

/// Three-state intent mode for AI query routing (PRD §3.3).
enum QueryMode: String, Sendable, Equatable, Hashable, CaseIterable {
    case dictionary
    case sentence
    case translation
}

/// Lexical classification used by prompt builders to tailor dictionary sections (PRD §4.1).
enum DictionaryEntryKind: String, Sendable, Equatable, Hashable {
    /// Single ASCII English word (optionally hyphenated, ≤20 chars), e.g. `raven`, `well-known`.
    case englishWord
    /// Two-word ASCII English phrase (≤40 non-space chars, no end punctuation), e.g. `look up`.
    case englishPhrase
    /// 1–4 pure CJK Unified Ideographs word/idiom, e.g. `釜底抽薪`, `翻譯`.
    case chineseWord
    /// Short non-numeric single-token abbreviation (≤12 chars, no end punctuation), e.g. `k8s`, `C++`.
    case shortAbbreviation
}

/// Lightweight tokenization and structural text metrics.
struct TextAnalysis: Sendable, Equatable {
    let normalizedText: String
    let wordCount: Int
    let sentenceCount: Int
    let hasEndPunctuation: Bool
    let hasMultipleParagraphs: Bool
    let isPureChinese: Bool
    let dictionaryKind: DictionaryEntryKind?
}

/// Pure routing switches decoupled from `Defaults` storage.
struct QueryRoutingConfig: Sendable, Equatable {
    let enableDictionary: Bool
    let enableSentence: Bool
    /// Source languages (BCP-47) eligible for `.sentence` breakdown. Defaults to English.
    let sentenceLanguages: Set<String>

    init(
        enableDictionary: Bool = true,
        enableSentence: Bool = true,
        sentenceLanguages: Set<String> = ["en"]
    ) {
        self.enableDictionary = enableDictionary
        self.enableSentence = enableSentence
        self.sentenceLanguages = sentenceLanguages
    }
}

/// Complete M2 → M3 routing handoff contract.
struct QueryRoute: Sendable, Equatable {
    let mode: QueryMode
    /// Cleaned query text from M1 (used verbatim for `.sentence` and `.translation`).
    let queryText: String
    /// Paired-quote-stripped text from M1 (used for dictionary headwords and analysis).
    let analysisText: String
    /// Effective source language (manual override takes precedence over detection; may be `nil`).
    let sourceLanguage: String?
    /// Target translation language resolved via `SupportedLanguages.resolvedTarget` (with auto-flip).
    let targetLanguage: String
    /// Language for explanations, etymology, grammar analysis, and section headings (pre-flip preference).
    let answerLanguage: String
    let analysis: TextAnalysis
}

/// Stateless, pure-function text analyzer and three-state query router.
enum QueryRouter {
    private static let endPunctuationCharacters: Set<Character> = [
        ".", "。", "?", "？", "!", "！", ";", "；", ":", "：", "…",
    ]
    private static let maxEnglishWordLength = 20
    private static let maxEnglishPhraseNonSpaceLength = 40
    private static let maxChineseWordLength = 4
    private static let maxShortAbbreviationLength = 12
    private static let maxSentenceCount = 2
    private static let maxSentenceWordCount = 50

    /// Tokenizes `text` with fresh `NLTokenizer` instances and classifies lexical features.
    static func analyze(_ text: String, sourceLanguage: String?) -> TextAnalysis {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return TextAnalysis(
                normalizedText: "",
                wordCount: 0,
                sentenceCount: 0,
                hasEndPunctuation: false,
                hasMultipleParagraphs: false,
                isPureChinese: false,
                dictionaryKind: nil
            )
        }

        let isPureChinese = Self.isPureChinese(trimmed)
        let nlLanguage = tokenizerLanguage(for: sourceLanguage, isPureChinese: isPureChinese)
        let wordCount = countWordTokens(in: trimmed, language: nlLanguage)
        let sentenceCount = countSentences(in: trimmed, language: nlLanguage)
        let hasEndPunctuation = trimmed.last.map(endPunctuationCharacters.contains) ?? false
        let hasMultipleParagraphs = Self.hasMultipleParagraphs(trimmed)
        let dictionaryKind = classifyDictionaryKind(
            trimmed,
            sourceLanguage: sourceLanguage,
            wordCount: wordCount,
            hasEndPunctuation: hasEndPunctuation,
            isPureChinese: isPureChinese
        )

        return TextAnalysis(
            normalizedText: trimmed,
            wordCount: wordCount,
            sentenceCount: sentenceCount,
            hasEndPunctuation: hasEndPunctuation,
            hasMultipleParagraphs: hasMultipleParagraphs,
            isPureChinese: isPureChinese,
            dictionaryKind: dictionaryKind
        )
    }

    /// Resolves source/target/answer languages (reusing `SupportedLanguages.resolvedTarget`) and `QueryMode`.
    static func route(
        cleanedText: String,
        unquotedText: String? = nil,
        configuredSource: String = "auto",
        detectedLanguage: String?,
        configuredTarget: String,
        favoriteTargetCodes: [String] = SupportedLanguages.defaultTargetCodes,
        config: QueryRoutingConfig = QueryRoutingConfig()
    ) -> QueryRoute {
        let effectiveSource: String? =
            if configuredSource != "auto", SupportedLanguages.codeSet.contains(configuredSource) {
                configuredSource
            } else {
                detectedLanguage
            }

        let preferredTarget = SupportedLanguages.resolvedTarget(
            configuredTarget,
            favoriteCodes: favoriteTargetCodes
        )
        let targetLanguage = SupportedLanguages.resolvedTarget(
            configuredTarget,
            detectedLanguage: effectiveSource,
            favoriteCodes: favoriteTargetCodes
        )
        let answerLanguage = preferredTarget

        let trimmedQuery = cleanedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAnalysis = (unquotedText ?? cleanedText).trimmingCharacters(in: .whitespacesAndNewlines)
        let analysis = analyze(trimmedAnalysis, sourceLanguage: effectiveSource)

        let mode = resolveMode(
            analysis: analysis,
            sourceLanguage: effectiveSource,
            preferredTarget: preferredTarget,
            config: config
        )

        return QueryRoute(
            mode: mode,
            queryText: trimmedQuery,
            analysisText: analysis.normalizedText,
            sourceLanguage: effectiveSource,
            targetLanguage: targetLanguage,
            answerLanguage: answerLanguage,
            analysis: analysis
        )
    }

    // MARK: - Mode Resolution

    private static func resolveMode(
        analysis: TextAnalysis,
        sourceLanguage: String?,
        preferredTarget: String,
        config: QueryRoutingConfig
    ) -> QueryMode {
        if config.enableDictionary, analysis.dictionaryKind != nil {
            return .dictionary
        }

        if config.enableSentence,
           let sourceLanguage,
           config.sentenceLanguages.contains(sourceLanguage),
           !sameLanguageFamily(sourceLanguage, preferredTarget),
           analysis.wordCount >= 1,
           analysis.wordCount > 1 || analysis.hasEndPunctuation,
           analysis.dictionaryKind != .englishWord,
           !analysis.hasMultipleParagraphs,
           analysis.sentenceCount <= maxSentenceCount,
           analysis.wordCount <= maxSentenceWordCount
        {
            return .sentence
        }

        return .translation
    }

    // MARK: - Tokenization

    private static func tokenizerLanguage(for sourceLanguage: String?, isPureChinese: Bool) -> NLLanguage? {
        if isPureChinese {
            return sourceLanguage == "zh-Hant" ? .traditionalChinese : .simplifiedChinese
        }
        guard let sourceLanguage else { return nil }
        switch sourceLanguage {
        case "zh-Hans": return .simplifiedChinese
        case "zh-Hant": return .traditionalChinese
        case "pt-BR": return .portuguese
        default: return NLLanguage(rawValue: sourceLanguage)
        }
    }

    private static func countWordTokens(in text: String, language: NLLanguage?) -> Int {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        if let language {
            tokenizer.setLanguage(language)
        }

        var count = 0
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let token = text[range]
            if token.unicodeScalars.contains(where: {
                !CharacterSet.whitespacesAndNewlines.contains($0) &&
                    !CharacterSet.punctuationCharacters.contains($0)
            }) {
                count += 1
            }
            return true
        }
        return count
    }

    private static func countSentences(in text: String, language: NLLanguage?) -> Int {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        if let language {
            tokenizer.setLanguage(language)
        }

        var count = 0
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            if !text[range].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                count += 1
            }
            return true
        }
        return count
    }

    // MARK: - Lexical Classification Helpers

    private static func classifyDictionaryKind(
        _ text: String,
        sourceLanguage: String?,
        wordCount: Int,
        hasEndPunctuation: Bool,
        isPureChinese: Bool
    ) -> DictionaryEntryKind? {
        if sourceLanguage == "en",
           text.count <= maxEnglishWordLength,
           isASCIIHyphenatedWord(text)
        {
            return .englishWord
        }

        if sourceLanguage == "en",
           !hasEndPunctuation,
           wordCount == 2,
           isASCIITwoWordPhrase(text)
        {
            return .englishPhrase
        }

        if let sourceLanguage,
           sourceLanguage.hasPrefix("zh"),
           isPureChinese,
           text.count >= 1,
           text.count <= maxChineseWordLength
        {
            return .chineseWord
        }

        let allowsAbbreviationLanguage: Bool =
            if sourceLanguage == "en" {
                text.contains(where: \.isLetter)
            } else if sourceLanguage == nil {
                isASCIIWithLetter(text)
            } else {
                false
            }

        if allowsAbbreviationLanguage,
           text.count <= maxShortAbbreviationLength,
           wordCount == 1,
           !hasEndPunctuation,
           !text.contains(where: \.isWhitespace),
           !isPureASCIIDigits(text)
        {
            return .shortAbbreviation
        }

        return nil
    }

    private static func isPureChinese(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { (0x4E00...0x9FFF).contains($0.value) }
    }

    private static func isASCIILetter(_ scalar: UnicodeScalar) -> Bool {
        (0x41...0x5A).contains(scalar.value) || (0x61...0x7A).contains(scalar.value)
    }

    /// Matches `^[A-Za-z]+(?:-[A-Za-z]+)*$` without relying on `NLTokenizer` keeping hyphens intact.
    private static func isASCIIHyphenatedWord(_ text: String) -> Bool {
        let scalars = text.unicodeScalars
        guard let first = scalars.first, let last = scalars.last,
              isASCIILetter(first), isASCIILetter(last)
        else { return false }

        var previousWasHyphen = false
        for scalar in scalars {
            if isASCIILetter(scalar) {
                previousWasHyphen = false
            } else if scalar == "-", !previousWasHyphen {
                previousWasHyphen = true
            } else {
                return false
            }
        }
        return true
    }

    /// Matches `^[A-Za-z]+[ \t]+[A-Za-z]+$` with total non-space length ≤ 40.
    private static func isASCIITwoWordPhrase(_ text: String) -> Bool {
        var wordLengths: [Int] = []
        var currentWordLength = 0

        for scalar in text.unicodeScalars {
            if isASCIILetter(scalar) {
                currentWordLength += 1
            } else if scalar == " " || scalar == "\t" {
                if currentWordLength > 0 {
                    wordLengths.append(currentWordLength)
                    currentWordLength = 0
                }
            } else {
                return false
            }
        }
        if currentWordLength > 0 {
            wordLengths.append(currentWordLength)
        }

        guard wordLengths.count == 2 else { return false }
        return (wordLengths[0] + wordLengths[1]) <= maxEnglishPhraseNonSpaceLength
    }

    private static func isPureASCIIDigits(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { (0x30...0x39).contains($0.value) }
    }

    private static func isASCIIWithLetter(_ text: String) -> Bool {
        var hasLetter = false
        for scalar in text.unicodeScalars {
            guard scalar.isASCII else { return false }
            if isASCIILetter(scalar) { hasLetter = true }
        }
        return hasLetter
    }

    /// Trimmed text has multiple paragraphs if it contains a blank line or exceeds 2 lines.
    private static func hasMultipleParagraphs(_ text: String) -> Bool {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count > 2
    }

    private static func sameLanguageFamily(_ lhs: String, _ rhs: String) -> Bool {
        if lhs.hasPrefix("zh"), rhs.hasPrefix("zh") { return true }
        return lhs == rhs
    }
}
