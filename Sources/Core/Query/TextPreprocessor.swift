import AppKit
import Foundation

/// Pure input-cleaning pipeline applied before language detection, query routing, and translation.
enum TextPreprocessor {
    struct Options: Sendable, Equatable {
        var automaticWordSegmentation: Bool = true
        var removeCodeCommentSymbols: Bool = true
        var replaceNewlineWithSpace: Bool = false

        static let `default` = Options()
    }

    struct QuotePair: Sendable, Equatable {
        let opening: Character
        let closing: Character
    }

    struct Result: Sendable, Equatable {
        /// Cleaned text for display and translation, preserving original paired-quote semantics.
        let text: String
        /// Quote-stripped text for routing, word-count, and dictionary lookup; equals `text` when unquoted.
        let unquotedText: String
        /// Matched outer quote pair if one was stripped into `unquotedText`.
        let strippedQuotePair: QuotePair?
        /// Whether a single code identifier token was split by underscore or camelCase.
        let didSegmentIdentifier: Bool

        var hasPairedQuotes: Bool { strippedQuotePair != nil }
        var isEmpty: Bool { text.isEmpty }
    }

    // MARK: - Constants

    private static let quotePairs: [Character: Character] = [
        "\"": "\"",
        "'": "'",
        "`": "`",
        "\u{201C}": "\u{201D}", // “ ”
        "\u{2018}": "\u{2019}", // ‘ ’
        "\u{00AB}": "\u{00BB}", // « »
        "\u{2039}": "\u{203A}", // ‹ ›
        "\u{300C}": "\u{300D}", // 「 」
        "\u{300E}": "\u{300F}", // 『 』
        "\u{300A}": "\u{300B}", // 《 》
        "\u{3008}": "\u{3009}", // 〈 〉
        "\u{FE41}": "\u{FE42}", // ﹁ ﹂
        "\u{FE43}": "\u{FE44}", // ﹃ ﹄
    ]

    private static let openingQuotes: Set<Character> = Set(quotePairs.keys)
    private static let closingQuotes: Set<Character> = Set(quotePairs.values)

    private static let sentenceEndingPunctuation: Set<Character> = [
        ".", "。", "?", "？", "!", "！", ";", "；", ":", "：", "…",
    ]

    private enum LineCommentKind {
        case doubleSlash
        case hash
        case asterisk
    }

    // MARK: - Public API

    @MainActor
    static func process(
        _ rawText: String,
        options: Options = .default
    ) -> Result {
        process(rawText, options: options, isNaturalWord: { isNaturalEnglishWord($0) })
    }

    nonisolated static func process(
        _ rawText: String,
        options: Options = .default,
        isNaturalWord: (String) -> Bool
    ) -> Result {
        var text = normalizeInput(rawText)

        guard !text.isEmpty else {
            return Result(
                text: "",
                unquotedText: "",
                strippedQuotePair: nil,
                didSegmentIdentifier: false
            )
        }

        if options.removeCodeCommentSymbols,
           let uncommented = removeCodeCommentSymbols(from: text) {
            text = uncommented
        }

        if options.replaceNewlineWithSpace {
            text = replaceNewlinesWithSpace(text)
        }

        let (unquoted, quotePair) = stripPairedQuotes(text)

        if options.automaticWordSegmentation,
           quotePair == nil,
           let segmented = segmentCodeIdentifier(text, isNaturalWord: isNaturalWord) {
            return Result(
                text: segmented,
                unquotedText: segmented,
                strippedQuotePair: nil,
                didSegmentIdentifier: true
            )
        }

        return Result(
            text: text,
            unquotedText: unquoted,
            strippedQuotePair: quotePair,
            didSegmentIdentifier: false
        )
    }

    /// Recognizes and strips a single outer pair from the 13 supported quote pairs.
    /// Rejects unbalanced leading/trailing quote runs, empty inner text, and early-closing inner quotes.
    nonisolated static func stripPairedQuotes(_ text: String) -> (unquoted: String, pair: QuotePair?) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else {
            return (trimmed, nil)
        }

        let leadingCount = trimmed.prefix { openingQuotes.contains($0) }.count
        let trailingCount = trimmed.reversed().prefix { closingQuotes.contains($0) }.count
        guard leadingCount == 1, trailingCount == 1 else {
            return (trimmed, nil)
        }

        guard let open = trimmed.first,
              let close = trimmed.last,
              quotePairs[open] == close
        else {
            return (trimmed, nil)
        }

        let rawInner = trimmed.dropFirst().dropLast()
        guard !rawInner.contains(close) else {
            return (trimmed, nil)
        }

        let inner = rawInner.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !inner.isEmpty else {
            return (trimmed, nil)
        }

        return (inner, QuotePair(opening: open, closing: close))
    }

    /// Returns `true` when plain-text input matches a code comment, single code identifier token,
    /// or single outer backtick-quoted term that `TextPreprocessor` should handle rather than
    /// short-circuiting as Markdown.
    nonisolated static func prefersPreprocessingOverMarkdown(
        _ rawText: String,
        options: Options = .default
    ) -> Bool {
        let normalized = normalizeInput(rawText)
        guard !normalized.isEmpty else { return false }

        if options.removeCodeCommentSymbols,
           extractBlockCommentLines(from: normalized) != nil
           || extractLineCommentLines(from: normalized) != nil
        {
            return true
        }

        if options.automaticWordSegmentation,
           isASCIIIdentifierToken(normalized)
        {
            return true
        }

        let (unquoted, quotePair) = stripPairedQuotes(normalized)
        if quotePair?.opening == "`", !unquoted.contains("\n") {
            return true
        }

        return false
    }

    /// Checks whether a pure ASCII letter token is a recognized English word via `NSSpellChecker`.
    /// Lowercases first because AppleSpell skips mixed-case camelCase identifiers as non-misspelled.
    @MainActor
    static func isNaturalEnglishWord(_ token: String) -> Bool {
        guard !token.isEmpty,
              token.unicodeScalars.allSatisfy(isASCIILetterScalar)
        else {
            return false
        }

        let range = NSSpellChecker.shared.checkSpelling(
            of: token.lowercased(),
            startingAt: 0,
            language: "en",
            wrap: false,
            inSpellDocumentWithTag: 0,
            wordCount: nil
        )
        return range.location == NSNotFound
    }

    // MARK: - Code Identifier Segmentation

    private static func normalizeInput(_ rawText: String) -> String {
        rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isASCIIIdentifierToken(_ token: String) -> Bool {
        !token.isEmpty
            && token.unicodeScalars.allSatisfy(isASCIIIdentifierScalar)
            && token.unicodeScalars.contains(where: isASCIILetterScalar)
    }

    private static func segmentCodeIdentifier(
        _ token: String,
        isNaturalWord: (String) -> Bool
    ) -> String? {
        guard isASCIIIdentifierToken(token) else {
            return nil
        }

        // Natural English words never contain `_`, while NSSpellChecker treats `_` as a word boundary.
        if token.contains("_") {
            let parts = token.split(separator: "_", omittingEmptySubsequences: true)
            guard !parts.isEmpty else { return nil }
            let segmented = parts
                .map { splitCamelCase(String($0)) }
                .joined(separator: " ")
            return segmented == token ? nil : segmented
        }

        // Short-word protection (e.g. "iOS", "js", "UI").
        guard token.count > 3 else {
            return nil
        }

        // Short-circuit pure lowercase, ALL_CAPS acronyms, and plain capitalized words before calling NSSpellChecker.
        guard hasCamelCaseBoundary(token) else {
            return nil
        }

        guard !isNaturalWord(token) else {
            return nil
        }

        let segmented = splitCamelCase(token)
        return segmented == token ? nil : segmented
    }

    private static func hasCamelCaseBoundary(_ token: String) -> Bool {
        let scalars = Array(token.unicodeScalars)
        guard scalars.count > 1 else { return false }

        for i in 1..<scalars.count where isASCIIUpperScalar(scalars[i]) {
            let prevIsLower = isASCIILowerScalar(scalars[i - 1])
            let nextIsLower = (i + 1 < scalars.count) && isASCIILowerScalar(scalars[i + 1])
            if prevIsLower || nextIsLower {
                return true
            }
        }
        return false
    }

    private static func splitCamelCase(_ segment: String) -> String {
        let scalars = Array(segment.unicodeScalars)
        guard scalars.count > 1 else { return segment }

        var output = ""
        output.unicodeScalars.reserveCapacity(scalars.count + 4)

        for i in scalars.indices {
            let current = scalars[i]
            if i > 0, isASCIIUpperScalar(current) {
                let prevIsLower = isASCIILowerScalar(scalars[i - 1])
                let nextIsLower = (i + 1 < scalars.count) && isASCIILowerScalar(scalars[i + 1])
                if prevIsLower || nextIsLower {
                    output.append(" ")
                }
            }
            output.unicodeScalars.append(current)
        }

        return output
    }

    // MARK: - Code Comment Stripping & Smart Line-Break Merging

    private static func removeCodeCommentSymbols(from text: String) -> String? {
        if let blockLines = extractBlockCommentLines(from: text) {
            return mergeWrappedLines(blockLines)
        }
        if let lineCommentLines = extractLineCommentLines(from: text) {
            return mergeWrappedLines(lineCommentLines)
        }
        return nil
    }

    private static func extractBlockCommentLines(from text: String) -> [String]? {
        guard text.count >= 4,
              text.hasPrefix("/*"),
              text.hasSuffix("*/")
        else {
            return nil
        }

        let afterOpen = text.index(text.startIndex, offsetBy: 2)
        let closingStart = text.index(text.endIndex, offsetBy: -2)
        // Reject inputs like `/* a */ code /* b */` where an earlier `*/` closes the block.
        guard let firstClose = text[afterOpen...].range(of: "*/"),
              firstClose.lowerBound == closingStart
        else {
            return nil
        }

        var body = text[afterOpen..<closingStart]
        while body.first == "*" { body.removeFirst() }
        while body.last == "*" { body.removeLast() }

        let stripped = body
            .components(separatedBy: "\n")
            .map { line -> String in
                if let withoutStar = stripPrefix(of: .asterisk, from: line) {
                    return withoutStar
                }
                return line.trimmingCharacters(in: .whitespaces)
            }

        return trimOuterEmptyLines(stripped)
    }

    private static func extractLineCommentLines(from text: String) -> [String]? {
        let lines = text.components(separatedBy: "\n")
        let nonEmptyLines = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !nonEmptyLines.isEmpty else { return nil }

        let kinds: [LineCommentKind] = [.doubleSlash, .hash, .asterisk]
        guard let matchedKind = kinds.first(where: { kind in
            nonEmptyLines.allSatisfy { stripPrefix(of: kind, from: $0) != nil }
        }) else {
            return nil
        }

        let stripped = lines.map { line -> String in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return "" }
            return stripPrefix(of: matchedKind, from: line) ?? trimmed
        }

        return trimOuterEmptyLines(stripped)
    }

    private static func stripPrefix(of kind: LineCommentKind, from line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }

        switch kind {
        case .doubleSlash:
            guard trimmed.hasPrefix("//") else { return nil }
            let rest = trimmed.drop { $0 == "/" }
            return rest.trimmingCharacters(in: .whitespaces)

        case .hash:
            guard trimmed.hasPrefix("#") else { return nil }
            let rest = trimmed.drop { $0 == "#" }
            guard rest.isEmpty || rest.first?.isWhitespace == true else { return nil }
            return rest.trimmingCharacters(in: .whitespaces)

        case .asterisk:
            guard trimmed.hasPrefix("*") else { return nil }
            let rest = trimmed.dropFirst()
            guard rest.isEmpty || rest.first?.isWhitespace == true else { return nil }
            return rest.trimmingCharacters(in: .whitespaces)
        }
    }

    private static func trimOuterEmptyLines(_ lines: [String]) -> [String]? {
        guard let first = lines.firstIndex(where: { !$0.isEmpty }),
              let last = lines.lastIndex(where: { !$0.isEmpty })
        else {
            return nil
        }
        return Array(lines[first...last])
    }

    private static func mergeWrappedLines(_ lines: [String]) -> String {
        guard lines.count > 1 else {
            return lines.first ?? ""
        }

        var maxWidth: Double = 0
        var totalWidth: Double = 0
        var totalScalars = 0
        let widths = lines.map { line -> Double in
            let width = displayWidth(of: line)
            if !line.isEmpty {
                maxWidth = max(maxWidth, width)
                totalWidth += width
                totalScalars += line.unicodeScalars.count
            }
            return width
        }

        let avgCharWidth = totalScalars > 0 ? totalWidth / Double(totalScalars) : 1.0
        var output = lines[0]

        for i in 1..<lines.count {
            let prev = lines[i - 1]
            let current = lines[i]

            if prev.isEmpty || current.isEmpty {
                output.append("\n")
                output.append(current)
                continue
            }

            let endsWithSentencePunct = prev.last.map { sentenceEndingPunctuation.contains($0) } ?? false
            let threshold = (isPredominantlyNoSpaceCJK(prev) ? 1.5 : 15.0) * avgCharWidth

            if !endsWithSentencePunct, (maxWidth - widths[i - 1]) <= threshold {
                let joinWithoutSpace =
                    prev.unicodeScalars.last.map(isNoSpaceCJKScalar) == true &&
                    current.unicodeScalars.first.map(isNoSpaceCJKScalar) == true
                if !joinWithoutSpace {
                    output.append(" ")
                }
                output.append(current)
            } else {
                output.append("\n")
                output.append(current)
            }
        }

        return output
    }

    private static func replaceNewlinesWithSpace(_ text: String) -> String {
        text
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    // MARK: - Unicode Scalar Helpers

    private static func displayWidth(of line: String) -> Double {
        var width = 0.0
        for scalar in line.unicodeScalars {
            width += isWideScalar(scalar) ? 2.0 : 1.0
        }
        return width
    }

    private static func isPredominantlyNoSpaceCJK(_ line: String) -> Bool {
        var cjkWidth = 0.0
        var otherWidth = 0.0
        for scalar in line.unicodeScalars {
            if CharacterSet.whitespaces.contains(scalar) { continue }
            if isNoSpaceCJKScalar(scalar) {
                cjkWidth += 2.0
            } else {
                otherWidth += isWideScalar(scalar) ? 2.0 : 1.0
            }
        }
        return cjkWidth > 0 && cjkWidth >= otherWidth
    }

    private static func isNoSpaceCJKScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3000...0x303F, // CJK Symbols and Punctuation
             0x3040...0x309F, // Hiragana
             0x30A0...0x30FF, // Katakana
             0x31F0...0x31FF, // Katakana Phonetic Extensions
             0x3400...0x4DBF, // CJK Unified Ideographs Extension A
             0x4E00...0x9FFF, // CJK Unified Ideographs
             0xF900...0xFAFF, // CJK Compatibility Ideographs
             0xFF01...0xFF60, // Fullwidth Forms & Punctuation
             0x20000...0x2EBEF: // CJK Extensions B-F
            true
        default:
            false
        }
    }

    private static func isWideScalar(_ scalar: Unicode.Scalar) -> Bool {
        if isNoSpaceCJKScalar(scalar) { return true }
        switch scalar.value {
        case 0x1100...0x11FF, // Hangul Jamo
             0x3130...0x318F, // Hangul Compatibility Jamo
             0xAC00...0xD7AF, // Hangul Syllables
             0xFFE0...0xFFE6: // Fullwidth Symbol Variants
            return true
        default:
            return false
        }
    }

    private static func isASCIIUpperScalar(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value >= 0x41 && scalar.value <= 0x5A
    }

    private static func isASCIILowerScalar(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value >= 0x61 && scalar.value <= 0x7A
    }

    private static func isASCIILetterScalar(_ scalar: Unicode.Scalar) -> Bool {
        isASCIIUpperScalar(scalar) || isASCIILowerScalar(scalar)
    }

    private static func isASCIIIdentifierScalar(_ scalar: Unicode.Scalar) -> Bool {
        isASCIILetterScalar(scalar)
            || (scalar.value >= 0x30 && scalar.value <= 0x39)
            || scalar.value == 0x5F
    }
}
