import Foundation
import Testing
@testable import MoePeek

@Suite struct TextPreprocessorTests {
    // MARK: - Empty & Normalization

    @MainActor @Test func emptyAndWhitespaceInputsReturnEmptyResult() {
        for raw in ["", "   ", "\t\n\r\n  "] {
            let result = TextPreprocessor.process(raw)
            #expect(result.isEmpty)
            #expect(result.text.isEmpty)
            #expect(result.unquotedText.isEmpty)
            #expect(!result.hasPairedQuotes)
            #expect(!result.didSegmentIdentifier)
        }
    }

    @MainActor @Test func normalizesCRLFAndTrimsOuterWhitespace() {
        let result = TextPreprocessor.process("  Hello\r\nworld  \r\n")
        #expect(result.text == "Hello\nworld")
        #expect(result.unquotedText == "Hello\nworld")
    }

    // MARK: - Paired Quotes (13 Pairs & Boundaries)

    @MainActor
    @Test(arguments: [
        ("\"", "\""),
        ("'", "'"),
        ("`", "`"),
        ("\u{201C}", "\u{201D}"), // “ ”
        ("\u{2018}", "\u{2019}"), // ‘ ’
        ("\u{00AB}", "\u{00BB}"), // « »
        ("\u{2039}", "\u{203A}"), // ‹ ›
        ("\u{300C}", "\u{300D}"), // 「 」
        ("\u{300E}", "\u{300F}"), // 『 』
        ("\u{300A}", "\u{300B}"), // 《 》
        ("\u{3008}", "\u{3009}"), // 〈 〉
        ("\u{FE41}", "\u{FE42}"), // ﹁ ﹂
        ("\u{FE43}", "\u{FE44}"), // ﹃ ﹄
    ])
    func recognizesAllThirteenQuotePairs(opening: String, closing: String) {
        let input = "\(opening)hello\(closing)"
        let result = TextPreprocessor.process(input)

        #expect(result.text == input)
        #expect(result.unquotedText == "hello")
        #expect(result.hasPairedQuotes)
        #expect(result.strippedQuotePair == TextPreprocessor.QuotePair(
            opening: Character(opening),
            closing: Character(closing)
        ))
        #expect(!result.didSegmentIdentifier)
    }

    @MainActor @Test func preservesOriginalQuotesWhileTrimmingUnquotedInnerSpaces() {
        let result = TextPreprocessor.process("\" hello \"")
        #expect(result.text == "\" hello \"")
        #expect(result.unquotedText == "hello")
        #expect(result.hasPairedQuotes)
    }

    @MainActor @Test func allowsDifferentInnerQuoteCharacter() {
        let result = TextPreprocessor.process("\"it's\"")
        #expect(result.text == "\"it's\"")
        #expect(result.unquotedText == "it's")
        #expect(result.hasPairedQuotes)
    }

    @MainActor @Test func rejectsUnbalancedEmptyNestedAndMultiSegmentQuotes() {
        let nonStripped = [
            "\"hello",
            "hello\"",
            "\"\"hello\"",
            "\"\"hello\"\"",
            "\u{201C}hello'",
            "\"\"",
            "\"   \"",
            "「」",
            "\"foo\" and \"bar\"",
            "\"",
        ]
        for input in nonStripped {
            let result = TextPreprocessor.process(input)
            #expect(!result.hasPairedQuotes, "Expected not stripped for \(input)")
            #expect(result.unquotedText == result.text)
        }
    }

    @MainActor @Test func pairedQuotesProtectCodeIdentifiersFromSegmentation() {
        for input in ["\"anchoredDraggable\"", "`hello_world`", "「GetHTTPCode」"] {
            let result = TextPreprocessor.process(input)
            #expect(result.text == input)
            #expect(result.hasPairedQuotes)
            #expect(!result.didSegmentIdentifier)
        }
    }

    // MARK: - Automatic Word Segmentation

    @MainActor @Test func splitsSnakeCaseIdentifiers() {
        let cases: [(String, String)] = [
            ("hello_world", "hello world"),
            ("get_user_id", "get user id"),
            ("MAX_RETRY_COUNT", "MAX RETRY COUNT"),
            ("__init__", "init"),
            ("_private", "private"),
            ("get_userID", "get user ID"),
        ]
        for (input, expected) in cases {
            let result = TextPreprocessor.process(input)
            #expect(result.text == expected)
            #expect(result.unquotedText == expected)
            #expect(result.didSegmentIdentifier)
        }
    }

    @MainActor @Test func splitsCamelCaseAndAcronymLookaheadIdentifiers() {
        let cases: [(String, String)] = [
            ("anchoredDraggable", "anchored Draggable"),
            ("GetHTTPCode", "Get HTTP Code"),
            ("XMLHttpRequest", "XML Http Request"),
            ("getUserById", "get User By Id"),
            ("requestID", "request ID"),
            ("base64Encode", "base64 Encode"),
            ("HTTP2Server", "HTTP2 Server"),
            ("getV2", "get V2"),
        ]
        for (input, expected) in cases {
            let result = TextPreprocessor.process(input)
            #expect(result.text == expected)
            #expect(result.unquotedText == expected)
            #expect(result.didSegmentIdentifier)
        }
    }

    @MainActor @Test func protectsAcronymsNaturalWordsShortTokensAndNonIdentifiers() {
        let protected = [
            "API",
            "HTTP",
            "JSON",
            "README",
            "album",
            "Apple",
            "iOS",
            "js",
            "UI",
            "JavaScript",
            "TypeScript",
            "WiFi",
            "well-known",
            "https://example.com/getUserById",
            "/usr/local/my_dir",
            "first_last@example.com",
            "测试Test",
            "iPhone手机",
            "![img-1](moepeek-attachment:img-1)",
            "12345",
            "___",
        ]
        for input in protected {
            let result = TextPreprocessor.process(input)
            #expect(result.text == input, "Expected unchanged for \(input)")
            #expect(!result.didSegmentIdentifier, "Unexpected segmentation for \(input)")
        }
    }

    @Test func respectsInjectableNaturalWordPredicate() {
        let kept = TextPreprocessor.process("CustomBrand", isNaturalWord: { $0 == "CustomBrand" })
        #expect(kept.text == "CustomBrand")
        #expect(!kept.didSegmentIdentifier)

        let split = TextPreprocessor.process("CustomBrand", isNaturalWord: { _ in false })
        #expect(split.text == "Custom Brand")
        #expect(split.didSegmentIdentifier)
    }

    @MainActor @Test func skipsSegmentationWhenDisabled() {
        let options = TextPreprocessor.Options(automaticWordSegmentation: false)
        let result = TextPreprocessor.process("anchoredDraggable", options: options)
        #expect(result.text == "anchoredDraggable")
        #expect(!result.didSegmentIdentifier)
    }

    // MARK: - Code Comment Stripping & Smart Line-Break Merging

    @MainActor @Test func stripsSingleAndMultiLineSlashCommentsAndMergesWrappedLines() {
        let input = """
            // This is a long comment line that wraps
            // onto the next line naturally.
            """
        let result = TextPreprocessor.process(input)
        #expect(result.text == "This is a long comment line that wraps onto the next line naturally.")

        let docSingle = TextPreprocessor.process("/// Fetches the active user profile.")
        #expect(docSingle.text == "Fetches the active user profile.")
    }

    @MainActor @Test func preservesParagraphBreaksAndShortHeadingLinesInComments() {
        let input = """
            // Overview
            // This is a much longer explanation line that reaches the column limit
            // and continues on the next line.
            //
            // Second paragraph starts here.
            """
        let result = TextPreprocessor.process(input)
        let expected = """
            Overview
            This is a much longer explanation line that reaches the column limit and continues on the next line.

            Second paragraph starts here.
            """
        #expect(result.text == expected)
    }

    @MainActor @Test func preservesNewlineAfterSentenceEndingPunctuationInComments() {
        let endings = [".", "?", "!", ";", ":", "...", "…"]
        for punct in endings {
            let input = """
                // First sentence ends cleanly\(punct)
                // Second sentence follows here
                """
            let result = TextPreprocessor.process(input)
            #expect(result.text == "First sentence ends cleanly\(punct)\nSecond sentence follows here")
        }
    }

    @MainActor @Test func stripsHashAndBlockComments() {
        let python = """
            # Loads configuration from disk and
            # applies fallback defaults.
            """
        #expect(TextPreprocessor.process(python).text == "Loads configuration from disk and applies fallback defaults.")

        let block = """
            /**
             * Resolves the target language for the
             * current translation session.
             */
            """
        #expect(TextPreprocessor.process(block).text == "Resolves the target language for the current translation session.")

        let inlineBlock = "/* quick note */"
        #expect(TextPreprocessor.process(inlineBlock).text == "quick note")

        let javadocSlice = """
             * First wrapped javadoc line
             * continues on line two.
            """
        #expect(TextPreprocessor.process(javadocSlice).text == "First wrapped javadoc line continues on line two.")
    }

    @MainActor @Test func handlesCJKAndMixedCommentsWithAppropriateSeparatorAndThreshold() {
        let chinese = """
            // 这是一段比较长的中文代码注释内容需要自动
            // 拼接到上一行末尾，不会插入多余空格。
            // 第二句应当保留换行。
            """
        let chineseResult = TextPreprocessor.process(chinese)
        #expect(chineseResult.text == "这是一段比较长的中文代码注释内容需要自动拼接到上一行末尾，不会插入多余空格。\n第二句应当保留换行。")

        let chineseShortFirstLine = """
            // 标题
            // 这是一段较长的中文正文说明内容需要保持独立一行。
            """
        #expect(TextPreprocessor.process(chineseShortFirstLine).text == "标题\n这是一段较长的中文正文说明内容需要保持独立一行。")

        let mixed = """
            // 在 macOS 平台上使用 Swift
            // 开发高性能原生应用。
            """
        #expect(TextPreprocessor.process(mixed).text == "在 macOS 平台上使用 Swift 开发高性能原生应用。")

        let korean = """
            // 이 함수는 사용자 설정을 불러오고
            // 기본값을 적용합니다.
            """
        #expect(TextPreprocessor.process(korean).text == "이 함수는 사용자 설정을 불러오고 기본값을 적용합니다.")
    }

    @MainActor @Test func doesNotCorruptMarkdownMixedCodeOrNonCommentMultilineText() {
        let samples = [
            "// comment\nlet x = 1",
            "/* a */ foo() /* b */",
            "# Heading\nBody paragraph",
            "**bold text**",
            "#include <stdio.h>",
            "*ptr",
            "//",
            "/**/",
            "Apple\nBanana",
            "- item 1\n- item 2",
        ]
        for sample in samples {
            let result = TextPreprocessor.process(sample)
            #expect(result.text == sample, "Expected untouched for \(sample)")
        }
    }

    @MainActor @Test func skipsCommentStrippingWhenDisabled() {
        let options = TextPreprocessor.Options(removeCodeCommentSymbols: false)
        let input = "// line one\n// line two"
        #expect(TextPreprocessor.process(input, options: options).text == input)
    }

    // MARK: - Replace Newline With Space & Pipeline Combinations

    @MainActor @Test func replacesNewlinesWithSpaceWhenEnabled() {
        let options = TextPreprocessor.Options(replaceNewlineWithSpace: true)
        let result = TextPreprocessor.process("Line one  \n\n  Line two\nLine three", options: options)
        #expect(result.text == "Line one Line two Line three")
    }

    @MainActor @Test func combinesCommentStrippingWithQuotesSegmentationAndNewlineReplacement() {
        let commentedIdentifier = TextPreprocessor.process("// anchoredDraggable")
        #expect(commentedIdentifier.text == "anchored Draggable")
        #expect(commentedIdentifier.didSegmentIdentifier)

        let commentedQuotedIdentifier = TextPreprocessor.process("// \"anchoredDraggable\"")
        #expect(commentedQuotedIdentifier.text == "\"anchoredDraggable\"")
        #expect(commentedQuotedIdentifier.unquotedText == "anchoredDraggable")
        #expect(commentedQuotedIdentifier.hasPairedQuotes)
        #expect(!commentedQuotedIdentifier.didSegmentIdentifier)

        let forceJoinComments = TextPreprocessor.process(
            "// Hello.\n// World.",
            options: TextPreprocessor.Options(
                removeCodeCommentSymbols: true,
                replaceNewlineWithSpace: true
            )
        )
        #expect(forceJoinComments.text == "Hello. World.")
    }

    // MARK: - Nonisolated Helpers & Markdown Disambiguation

    @Test func nonisolatedHelpersSupportQuoteStrippingAndMarkdownDisambiguation() {
        let stripped = TextPreprocessor.stripPairedQuotes("`raven`")
        #expect(stripped.unquoted == "raven")
        #expect(stripped.pair == TextPreprocessor.QuotePair(opening: "`", closing: "`"))

        // Code comments, single identifiers, and single outer backtick terms prefer preprocessing.
        #expect(TextPreprocessor.prefersPreprocessingOverMarkdown("# Python comment\n# second line"))
        #expect(TextPreprocessor.prefersPreprocessingOverMarkdown("/**\n * Javadoc line\n */"))
        #expect(TextPreprocessor.prefersPreprocessingOverMarkdown(" * Javadoc slice\n * line two"))
        #expect(TextPreprocessor.prefersPreprocessingOverMarkdown("// 1. Hello world."))
        #expect(TextPreprocessor.prefersPreprocessingOverMarkdown("__init__"))
        #expect(TextPreprocessor.prefersPreprocessingOverMarkdown("`raven`"))

        // Respects disabled preprocessing options.
        let commentsDisabled = TextPreprocessor.Options(removeCodeCommentSymbols: false)
        #expect(!TextPreprocessor.prefersPreprocessingOverMarkdown("# Heading", options: commentsDisabled))
        #expect(!TextPreprocessor.prefersPreprocessingOverMarkdown("/**\n * Javadoc\n */", options: commentsDisabled))

        let segmentationDisabled = TextPreprocessor.Options(automaticWordSegmentation: false)
        #expect(!TextPreprocessor.prefersPreprocessingOverMarkdown("__init__", options: segmentationDisabled))

        // Genuine Markdown constructs stay Markdown.
        #expect(!TextPreprocessor.prefersPreprocessingOverMarkdown("# Heading\n\nBody paragraph"))
        #expect(!TextPreprocessor.prefersPreprocessingOverMarkdown("**bold text**"))
        #expect(!TextPreprocessor.prefersPreprocessingOverMarkdown("__bold text__"))
        #expect(!TextPreprocessor.prefersPreprocessingOverMarkdown("___"))
        #expect(!TextPreprocessor.prefersPreprocessingOverMarkdown("Use `git status` to inspect"))
        #expect(!TextPreprocessor.prefersPreprocessingOverMarkdown("```swift\nlet a = 1\n```"))
        #expect(!TextPreprocessor.prefersPreprocessingOverMarkdown("- item 1\n- item 2"))
    }
}
