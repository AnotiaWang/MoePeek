import Testing
@testable import MoePeek

@Suite struct QueryRouterTests {
    // MARK: - Dictionary Mode: English Words, Phrases & Abbreviations

    @Test(arguments: [
        "raven",
        "well-known",
        "state-of-the-art",
        "internationalization", // 20 chars exact boundary
        "js",
        "API",
    ])
    func routesEnglishSingleWordsToDictionary(word: String) {
        let route = QueryRouter.route(
            cleanedText: word,
            detectedLanguage: "en",
            configuredTarget: "zh-Hans"
        )

        #expect(route.mode == .dictionary)
        #expect(route.analysis.dictionaryKind == .englishWord)
        #expect(route.sourceLanguage == "en")
        #expect(route.targetLanguage == "zh-Hans")
        #expect(route.answerLanguage == "zh-Hans")
    }

    @Test func rejectsOverLengthEnglishWordFromDictionary() {
        let route = QueryRouter.route(
            cleanedText: "internationalizations", // 21 chars
            detectedLanguage: "en",
            configuredTarget: "zh-Hans"
        )

        #expect(route.mode == .translation)
        #expect(route.analysis.dictionaryKind == nil)
    }

    @Test(arguments: [
        "look up",
        "give   up",
        "pull\toff",
    ])
    func routesEnglishTwoWordPhrasesToDictionary(phrase: String) {
        let route = QueryRouter.route(
            cleanedText: phrase,
            detectedLanguage: "en",
            configuredTarget: "zh-Hans"
        )

        #expect(route.mode == .dictionary)
        #expect(route.analysis.dictionaryKind == .englishPhrase)
        #expect(route.analysis.wordCount == 2)
    }

    @Test func routesTwoWordPhraseWithEndPunctuationOrNewlineToSentence() {
        let punctuated = QueryRouter.route(
            cleanedText: "look up.",
            detectedLanguage: "en",
            configuredTarget: "zh-Hans"
        )
        #expect(punctuated.mode == .sentence)
        #expect(punctuated.analysis.dictionaryKind == nil)
        #expect(punctuated.analysis.hasEndPunctuation)

        let multiline = QueryRouter.route(
            cleanedText: "hello\nworld",
            detectedLanguage: "en",
            configuredTarget: "zh-Hans"
        )
        #expect(multiline.mode == .sentence)
        #expect(multiline.analysis.dictionaryKind == nil)
    }

    struct AbbreviationCase: Sendable {
        let text: String
        let detected: String?
    }

    @Test(arguments: [
        AbbreviationCase(text: "k8s", detected: nil),
        AbbreviationCase(text: "C++", detected: nil),
        AbbreviationCase(text: "iOS18", detected: "en"),
        AbbreviationCase(text: "3D", detected: "en"),
    ])
    func routesShortAbbreviationsToDictionaryEvenWhenDetectionIsNil(
        _ testCase: AbbreviationCase
    ) {
        let route = QueryRouter.route(
            cleanedText: testCase.text,
            detectedLanguage: testCase.detected,
            configuredTarget: "zh-Hans"
        )

        #expect(route.mode == .dictionary)
        #expect(route.analysis.dictionaryKind == .shortAbbreviation)
        #expect(route.analysis.wordCount == 1)
    }

    @Test func rejectsPureDigitsAndPunctuatedAbbreviationsFromDictionary() {
        let digits = QueryRouter.route(
            cleanedText: "12345",
            detectedLanguage: nil,
            configuredTarget: "zh-Hans"
        )
        #expect(digits.mode == .translation)
        #expect(digits.analysis.dictionaryKind == nil)

        let digitsAsEnglish = QueryRouter.route(
            cleanedText: "12345",
            detectedLanguage: "en",
            configuredTarget: "zh-Hans"
        )
        #expect(digitsAsEnglish.mode == .translation)

        let punctuatedAbbrev = QueryRouter.route(
            cleanedText: "API.",
            detectedLanguage: "en",
            configuredTarget: "zh-Hans"
        )
        #expect(punctuatedAbbrev.mode == .sentence)
        #expect(punctuatedAbbrev.analysis.dictionaryKind == nil)
    }

    // MARK: - Dictionary Mode: Chinese Words / Idioms & Auto-Flip

    @Test(arguments: ["猫", "你好", "釜底抽薪"])
    func routesSimplifiedChineseWordsToDictionaryAndPreservesChineseAnswerLanguage(word: String) {
        let route = QueryRouter.route(
            cleanedText: word,
            detectedLanguage: "zh-Hans",
            configuredTarget: "zh-Hans"
        )

        #expect(route.mode == .dictionary)
        #expect(route.analysis.dictionaryKind == .chineseWord)
        #expect(route.analysis.isPureChinese)
        #expect(route.sourceLanguage == "zh-Hans")
        #expect(route.targetLanguage == "en")
        #expect(route.answerLanguage == "zh-Hans")
    }

    @Test func routesTraditionalChineseWordWithoutFlippingWhenTargetIsSimplified() {
        let route = QueryRouter.route(
            cleanedText: "翻譯",
            detectedLanguage: "zh-Hant",
            configuredTarget: "zh-Hans"
        )

        #expect(route.mode == .dictionary)
        #expect(route.analysis.dictionaryKind == .chineseWord)
        #expect(route.sourceLanguage == "zh-Hant")
        #expect(route.targetLanguage == "zh-Hans")
        #expect(route.answerLanguage == "zh-Hans")
    }

    @Test(arguments: ["釜底抽薪。", "今天天气真好"])
    func routesPunctuatedOrOverFourCharChineseToTranslation(text: String) {
        let route = QueryRouter.route(
            cleanedText: text,
            detectedLanguage: "zh-Hans",
            configuredTarget: "zh-Hans"
        )

        #expect(route.mode == .translation)
        #expect(route.analysis.dictionaryKind == nil)
        #expect(route.targetLanguage == "en")
        #expect(route.answerLanguage == "zh-Hans")
    }

    // MARK: - M1 Handoff (Code Segmentation & Paired Quotes)

    @Test func routesSegmentedCodeIdentifierToSentence() {
        // After M1 splits `getHTTPResponseCode` → `get HTTP Response Code`
        let route = QueryRouter.route(
            cleanedText: "get HTTP Response Code",
            detectedLanguage: "en",
            configuredTarget: "zh-Hans"
        )

        #expect(route.mode == .sentence)
        #expect(route.analysis.wordCount == 4)
        #expect(route.analysis.sentenceCount == 1)
    }

    @Test func usesUnquotedTextForAnalysisWhilePreservingCleanedQueryText() {
        let route = QueryRouter.route(
            cleanedText: "\"raven\"",
            unquotedText: "raven",
            detectedLanguage: "en",
            configuredTarget: "zh-Hans"
        )

        #expect(route.mode == .dictionary)
        #expect(route.analysis.dictionaryKind == .englishWord)
        #expect(route.queryText == "\"raven\"")
        #expect(route.analysisText == "raven")
    }

    // MARK: - Sentence Mode Boundaries

    @Test func enforcesFiftyWordSentenceThreshold() {
        let fiftyWords = Array(repeating: "word", count: 50).joined(separator: " ") + "."
        let fiftyOneWords = Array(repeating: "word", count: 51).joined(separator: " ") + "."

        let atLimit = QueryRouter.route(
            cleanedText: fiftyWords,
            detectedLanguage: "en",
            configuredTarget: "zh-Hans"
        )
        #expect(atLimit.analysis.wordCount == 50)
        #expect(atLimit.analysis.sentenceCount == 1)
        #expect(atLimit.mode == .sentence)

        let overLimit = QueryRouter.route(
            cleanedText: fiftyOneWords,
            detectedLanguage: "en",
            configuredTarget: "zh-Hans"
        )
        #expect(overLimit.analysis.wordCount == 51)
        #expect(overLimit.mode == .translation)
    }

    @Test func enforcesTwoSentenceThreshold() {
        let twoSentences = QueryRouter.route(
            cleanedText: "Hello, world! How are you?",
            detectedLanguage: "en",
            configuredTarget: "zh-Hans"
        )
        #expect(twoSentences.analysis.sentenceCount == 2)
        #expect(twoSentences.mode == .sentence)

        let threeSentences = QueryRouter.route(
            cleanedText: "I came. I saw. I conquered.",
            detectedLanguage: "en",
            configuredTarget: "zh-Hans"
        )
        #expect(threeSentences.analysis.sentenceCount == 3)
        #expect(threeSentences.mode == .translation)
    }

    @Test func routesMultiParagraphAndThreeLineTextToTranslation() {
        let blankLineParagraphs = QueryRouter.route(
            cleanedText: "First line.\n\nSecond line.",
            detectedLanguage: "en",
            configuredTarget: "zh-Hans"
        )
        #expect(blankLineParagraphs.analysis.hasMultipleParagraphs)
        #expect(blankLineParagraphs.mode == .translation)

        let threeLines = QueryRouter.route(
            cleanedText: "Line one\nLine two\nLine three",
            detectedLanguage: "en",
            configuredTarget: "zh-Hans"
        )
        #expect(threeLines.analysis.hasMultipleParagraphs)
        #expect(threeLines.mode == .translation)

        let twoLines = QueryRouter.route(
            cleanedText: "Line one.\nLine two.",
            detectedLanguage: "en",
            configuredTarget: "zh-Hans"
        )
        #expect(!twoLines.analysis.hasMultipleParagraphs)
        #expect(twoLines.mode == .sentence)
    }

    @Test func distinguishesSingleWordWithEndPunctuationFromPurePunctuation() {
        let exclamation = QueryRouter.route(
            cleanedText: "Really?",
            detectedLanguage: "en",
            configuredTarget: "zh-Hans"
        )
        #expect(exclamation.mode == .sentence)
        #expect(exclamation.analysis.wordCount == 1)
        #expect(exclamation.analysis.hasEndPunctuation)

        for emptyLike in ["...", "   ", ""] {
            let route = QueryRouter.route(
                cleanedText: emptyLike,
                detectedLanguage: "en",
                configuredTarget: "zh-Hans"
            )
            #expect(route.mode == .translation)
            #expect(route.analysis.wordCount == 0)
        }
    }

    // MARK: - Language Preferences, Native Guard & Mode Toggles

    @Test func blocksSentenceModeForNativeLanguageInput() {
        let englishNative = QueryRouter.route(
            cleanedText: "The stock market has now reached a plateau.",
            detectedLanguage: "en",
            configuredTarget: "en"
        )
        #expect(englishNative.mode == .translation)
        #expect(englishNative.targetLanguage == "zh-Hans")
        #expect(englishNative.answerLanguage == "en")

        let englishNativeLookingUpChineseIdiom = QueryRouter.route(
            cleanedText: "釜底抽薪",
            detectedLanguage: "zh-Hans",
            configuredTarget: "en"
        )
        #expect(englishNativeLookingUpChineseIdiom.mode == .dictionary)
        #expect(englishNativeLookingUpChineseIdiom.targetLanguage == "en")
        #expect(englishNativeLookingUpChineseIdiom.answerLanguage == "en")
    }

    @Test func routesJapaneseToTranslationByDefaultAndSupportsSentenceLanguageExtension() {
        let jaWord = QueryRouter.route(
            cleanedText: "猫",
            detectedLanguage: "ja",
            configuredTarget: "zh-Hans"
        )
        #expect(jaWord.mode == .translation)
        #expect(jaWord.targetLanguage == "zh-Hans")
        #expect(jaWord.answerLanguage == "zh-Hans")

        let jaSentenceDefault = QueryRouter.route(
            cleanedText: "日本語のテストです。",
            detectedLanguage: "ja",
            configuredTarget: "zh-Hans"
        )
        #expect(jaSentenceDefault.mode == .translation)

        let jaSentenceExtended = QueryRouter.route(
            cleanedText: "日本語のテストです。",
            detectedLanguage: "ja",
            configuredTarget: "zh-Hans",
            config: QueryRoutingConfig(sentenceLanguages: ["en", "ja"])
        )
        #expect(jaSentenceExtended.mode == .sentence)
    }

    @Test func respectsCustomFavoritesFlipAndManualSourceOverride() {
        let customFlip = QueryRouter.route(
            cleanedText: "To jest długie zdanie po polsku.",
            detectedLanguage: "pl",
            configuredTarget: "pl",
            favoriteTargetCodes: ["es", "en", "pl"]
        )
        #expect(customFlip.mode == .translation)
        #expect(customFlip.targetLanguage == "es")
        #expect(customFlip.answerLanguage == "pl")

        let manualSource = QueryRouter.route(
            cleanedText: "API",
            configuredSource: "en",
            detectedLanguage: nil,
            configuredTarget: "zh-Hans"
        )
        #expect(manualSource.sourceLanguage == "en")
        #expect(manualSource.mode == .dictionary)
        #expect(manualSource.analysis.dictionaryKind == .englishWord)
    }

    @Test func respectsDictionaryAndSentenceFeatureToggles() {
        let dictOffWord = QueryRouter.route(
            cleanedText: "well-known",
            detectedLanguage: "en",
            configuredTarget: "zh-Hans",
            config: QueryRoutingConfig(enableDictionary: false, enableSentence: true)
        )
        #expect(dictOffWord.mode == .translation)

        let dictOffPhrase = QueryRouter.route(
            cleanedText: "look up",
            detectedLanguage: "en",
            configuredTarget: "zh-Hans",
            config: QueryRoutingConfig(enableDictionary: false, enableSentence: true)
        )
        #expect(dictOffPhrase.mode == .sentence)

        let bothOff = QueryRouter.route(
            cleanedText: "look up",
            detectedLanguage: "en",
            configuredTarget: "zh-Hans",
            config: QueryRoutingConfig(enableDictionary: false, enableSentence: false)
        )
        #expect(bothOff.mode == .translation)

        let sentenceOff = QueryRouter.route(
            cleanedText: "Ukraine may get another Patriot battery.",
            detectedLanguage: "en",
            configuredTarget: "zh-Hans",
            config: QueryRoutingConfig(enableDictionary: true, enableSentence: false)
        )
        #expect(sentenceOff.mode == .translation)
    }
}
