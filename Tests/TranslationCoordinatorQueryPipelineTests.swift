import Defaults
import Foundation
import SwiftUI
import Testing
@testable import MoePeek

@Suite(.serialized)
@MainActor
struct TranslationCoordinatorQueryPipelineTests {
    // MARK: - Defaults Contract

    @Test func mvpQueryDefaultsHaveExpectedInitialValues() {
        #expect(Defaults.Keys.automaticWordSegmentation.defaultValue == true)
        #expect(Defaults.Keys.removeCodeCommentSymbols.defaultValue == true)
        #expect(Defaults.Keys.replaceNewlineWithSpace.defaultValue == false)
        #expect(Defaults.Keys.enableAIDictionary.defaultValue == true)
        #expect(Defaults.Keys.enableAISentence.defaultValue == true)
        #expect(Defaults.Keys.ttsAutoPlayWordAudio.defaultValue == false)
    }

    // MARK: - M1 Preprocessing Integration

    @Test func segmentsCodeIdentifierAndStripsCommentsWhenEnabled() async {
        let env = LanguageDefaultsScope(source: "en", target: "zh-Hans")
        defer { env.restore() }

        let capture = CapturedRequestStore()
        let llm = CapturingLLMProvider(id: "llm", store: capture)
        let coordinator = makeCoordinator(
            providers: [llm],
            settings: .init(
                preprocessing: .init(
                    automaticWordSegmentation: true,
                    removeCodeCommentSymbols: true,
                    replaceNewlineWithSpace: false
                ),
                routing: .init(enableDictionary: true, enableSentence: true)
            )
        )

        coordinator.translate("parseJSONData")
        #expect(await eventually { isCompleted(coordinator.providerStates["llm"]) })
        #expect(coordinator.sourceText == "parse JSON Data")
        #expect(await capture.last(for: "llm")?.text == "parse JSON Data")

        coordinator.translate("// Handles token refresh\n// across sessions.")
        #expect(await eventually { isCompleted(coordinator.providerStates["llm"]) })
        #expect(coordinator.sourceText == "Handles token refresh across sessions.")
        #expect(coordinator.currentQueryMode == .sentence)
    }

    @Test func respectsDisabledPreprocessingSwitches() async {
        let env = LanguageDefaultsScope(source: "en", target: "zh-Hans")
        defer { env.restore() }

        let capture = CapturedRequestStore()
        let llm = CapturingLLMProvider(id: "llm", store: capture)
        let coordinator = makeCoordinator(
            providers: [llm],
            settings: .init(
                preprocessing: .init(
                    automaticWordSegmentation: false,
                    removeCodeCommentSymbols: false,
                    replaceNewlineWithSpace: false
                ),
                routing: .init(enableDictionary: true, enableSentence: true)
            )
        )

        coordinator.translate("parseJSONData")
        #expect(await eventually { isCompleted(coordinator.providerStates["llm"]) })
        #expect(coordinator.sourceText == "parseJSONData")

        coordinator.translate("// keep comment")
        #expect(await eventually { isCompleted(coordinator.providerStates["llm"]) })
        #expect(coordinator.sourceText == "// keep comment")
    }

    @Test func fallsBackToTrimmedTextWhenCommentStrippingBecomesEmpty() async {
        let env = LanguageDefaultsScope(source: "en", target: "zh-Hans")
        defer { env.restore() }

        let capture = CapturedRequestStore()
        let llm = CapturingLLMProvider(id: "llm", store: capture)
        let coordinator = makeCoordinator(providers: [llm])

        coordinator.translate("  //   ")
        #expect(await eventually { isCompleted(coordinator.providerStates["llm"]) })
        #expect(coordinator.globalError == nil)
        #expect(coordinator.sourceText == "//")
    }

    // MARK: - M2 Routing & M3 Prompt Injection

    @Test func routesDictionaryWordAndInjectsUnquotedHeadwordForLLM() async {
        let env = LanguageDefaultsScope(source: "en", target: "zh-Hans")
        defer { env.restore() }

        let capture = CapturedRequestStore()
        let llm = CapturingLLMProvider(id: "llm", store: capture)
        let coordinator = makeCoordinator(providers: [llm])

        coordinator.translate("\"raven\"")
        #expect(await eventually { isCompleted(coordinator.providerStates["llm"]) })

        #expect(coordinator.sourceText == "\"raven\"")
        #expect(coordinator.currentQueryMode == .dictionary)
        #expect(coordinator.isDictionaryMode)
        #expect(coordinator.dictionaryHeadword == "raven")
        #expect(coordinator.isSingleEnglishDictionaryWord)
        #expect(coordinator.effectiveQueryMode(for: llm) == .dictionary)

        let captured = await capture.last(for: "llm")
        let messages = try? #require(captured?.chatMessages)
        #expect((messages?.count ?? 0) >= 3)
        #expect(messages?.first?.role == .system)
        #expect(messages?.first?.content.contains("dictionary") == true)
        // Dictionary prompt uses quote-stripped headword `raven`, not `"raven"`.
        #expect(messages?.last?.content.contains("\"\"\"raven\"\"\"") == true)
    }

    @Test func routesEnglishSentenceToSentenceModeAndRespectsDisableSwitches() async {
        let env = LanguageDefaultsScope(source: "en", target: "zh-Hans")
        defer { env.restore() }

        let capture = CapturedRequestStore()
        let llm = CapturingLLMProvider(id: "llm", store: capture)
        var routing = QueryRoutingConfig(enableDictionary: true, enableSentence: true)
        let coordinator = makeCoordinator(
            providers: [llm],
            settingsProvider: {
                .init(preprocessing: .default, routing: routing)
            }
        )

        coordinator.translate("The swift fox jumps over the lazy dog.")
        #expect(await eventually { isCompleted(coordinator.providerStates["llm"]) })
        #expect(coordinator.currentQueryMode == .sentence)
        #expect(!coordinator.isDictionaryMode)
        #expect(!coordinator.isSingleEnglishDictionaryWord)
        #expect(await capture.last(for: "llm")?.chatMessages?.first?.content.contains("four-section") == true)

        routing = QueryRoutingConfig(enableDictionary: false, enableSentence: false)
        coordinator.translate("raven")
        #expect(await eventually { isCompleted(coordinator.providerStates["llm"]) })
        #expect(coordinator.currentQueryMode == .translation)
        #expect(!coordinator.isSingleEnglishDictionaryWord)
        #expect(await capture.last(for: "llm")?.chatMessages?.first?.content.contains("professional translator") == true)
    }

    @Test func skipsPreprocessingAndForcesTranslationForRichMarkdown() async {
        let env = LanguageDefaultsScope(source: "en", target: "zh-Hans")
        defer { env.restore() }

        let capture = CapturedRequestStore()
        let llm = CapturingLLMProvider(id: "llm", store: capture)
        let traditional = CapturingTraditionalProvider(id: "google", store: capture)
        let coordinator = makeCoordinator(providers: [llm, traditional])

        let attachment = SourceImageAttachment(id: "img-1", data: Data([0x89, 0x50, 0x4E, 0x47]))
        let markdown = "# Heading\n\n**raven** ![img-1](moepeek-attachment:img-1)"
        coordinator.translate(document: RichSourceDocument(markdown: markdown, attachments: [attachment.id: attachment]))

        #expect(await eventually { coordinator.allFinished })
        #expect(coordinator.sourceIsMarkdown)
        #expect(coordinator.sourceText == markdown)
        #expect(coordinator.currentQueryMode == .translation)
        #expect(coordinator.effectiveQueryMode(for: llm) == .translation)

        let llmRequest = await capture.last(for: "llm")
        #expect(llmRequest?.sourceIsMarkdown == true)
        #expect(llmRequest?.text == markdown)
        #expect(llmRequest?.chatMessages?.first?.content.contains(TranslationRequestContext.markdownPromptAddendum) == true)

        let tradRequest = await capture.last(for: "google")
        #expect(tradRequest?.sourceIsMarkdown == false)
        #expect(tradRequest?.chatMessages == nil)
        #expect(tradRequest?.text.contains("moepeek-attachment") == false)
        #expect(tradRequest?.text.contains("raven") == true)
    }

    // MARK: - Markdown vs Preprocessing Disambiguation & Single Source of Truth

    @Test func stripsHashCommentsWithoutMarkdownShortCircuit() async {
        let env = LanguageDefaultsScope(source: "en", target: "zh-Hans")
        defer { env.restore() }

        let capture = CapturedRequestStore()
        let llm = CapturingLLMProvider(id: "llm", store: capture)
        let coordinator = makeCoordinator(providers: [llm])

        let pythonComment = """
            # Loads configuration from disk and
            # applies fallback defaults.
            """
        coordinator.translate(pythonComment)
        #expect(await eventually { isCompleted(coordinator.providerStates["llm"]) })

        #expect(!coordinator.sourceIsMarkdown)
        #expect(coordinator.sourceText == "Loads configuration from disk and applies fallback defaults.")
        #expect(coordinator.currentQueryMode == .sentence)
        #expect(coordinator.effectiveQueryMode(for: llm) == .sentence)

        let captured = await capture.last(for: "llm")
        #expect(captured?.sourceIsMarkdown == false)
        #expect(captured?.text == "Loads configuration from disk and applies fallback defaults.")
        #expect(captured?.chatMessages?.first?.content.contains("four-section") == true)
        #expect(captured?.chatMessages?.first?.content.contains(TranslationRequestContext.markdownPromptAddendum) == false)
    }

    @Test func stripsMultilineJavadocAndStarSliceWithoutMarkdownShortCircuit() async {
        let env = LanguageDefaultsScope(source: "en", target: "zh-Hans")
        defer { env.restore() }

        let capture = CapturedRequestStore()
        let llm = CapturingLLMProvider(id: "llm", store: capture)
        let coordinator = makeCoordinator(providers: [llm])

        let javadoc = """
            /**
             * Resolves the target language for the
             * current translation session.
             */
            """
        coordinator.translate(javadoc)
        #expect(await eventually { isCompleted(coordinator.providerStates["llm"]) })

        #expect(!coordinator.sourceIsMarkdown)
        #expect(coordinator.sourceText == "Resolves the target language for the current translation session.")
        #expect(coordinator.currentQueryMode == .sentence)
        #expect(coordinator.effectiveQueryMode(for: llm) == .sentence)

        let blockRequest = await capture.last(for: "llm")
        #expect(blockRequest?.sourceIsMarkdown == false)
        #expect(blockRequest?.text == "Resolves the target language for the current translation session.")
        #expect(blockRequest?.chatMessages?.first?.content.contains("four-section") == true)
        #expect(blockRequest?.chatMessages?.first?.content.contains(TranslationRequestContext.markdownPromptAddendum) == false)

        let starSlice = """
             * First wrapped javadoc line
             * continues on line two.
            """
        coordinator.translate(starSlice)
        #expect(await eventually { isCompleted(coordinator.providerStates["llm"]) })

        #expect(!coordinator.sourceIsMarkdown)
        #expect(coordinator.sourceText == "First wrapped javadoc line continues on line two.")
        #expect(coordinator.currentQueryMode == .sentence)
        #expect(await capture.last(for: "llm")?.sourceIsMarkdown == false)
    }

    @Test func routesBacktickQuotedWordToDictionaryWithoutMarkdownShortCircuit() async {
        let env = LanguageDefaultsScope(source: "en", target: "zh-Hans")
        defer { env.restore() }

        let capture = CapturedRequestStore()
        let llm = CapturingLLMProvider(id: "llm", store: capture)
        let coordinator = makeCoordinator(providers: [llm])

        coordinator.translate("`raven`")
        #expect(await eventually { isCompleted(coordinator.providerStates["llm"]) })

        #expect(!coordinator.sourceIsMarkdown)
        #expect(coordinator.sourceText == "`raven`")
        #expect(coordinator.currentQueryMode == .dictionary)
        #expect(coordinator.isDictionaryMode)
        #expect(coordinator.dictionaryHeadword == "raven")
        #expect(coordinator.isSingleEnglishDictionaryWord)
        #expect(coordinator.effectiveQueryMode(for: llm) == .dictionary)

        let captured = await capture.last(for: "llm")
        #expect(captured?.sourceIsMarkdown == false)
        #expect(captured?.chatMessages?.first?.content.contains("dictionary") == true)
        #expect(captured?.chatMessages?.first?.content.contains(TranslationRequestContext.markdownPromptAddendum) == false)
        #expect(captured?.chatMessages?.last?.content.contains("\"\"\"raven\"\"\"") == true)
    }

    @Test func segmentsPythonDunderIdentifierWithoutMarkdownShortCircuit() async {
        let env = LanguageDefaultsScope(source: "en", target: "zh-Hans")
        defer { env.restore() }

        let capture = CapturedRequestStore()
        let llm = CapturingLLMProvider(id: "llm", store: capture)
        let coordinator = makeCoordinator(providers: [llm])

        coordinator.translate("__init__")
        #expect(await eventually { isCompleted(coordinator.providerStates["llm"]) })

        #expect(!coordinator.sourceIsMarkdown)
        #expect(coordinator.sourceText == "init")
        #expect(coordinator.currentQueryMode == .dictionary)
        #expect(coordinator.isDictionaryMode)
        #expect(coordinator.dictionaryHeadword == "init")
        #expect(coordinator.isSingleEnglishDictionaryWord)
        #expect(coordinator.effectiveQueryMode(for: llm) == .dictionary)

        let captured = await capture.last(for: "llm")
        #expect(captured?.sourceIsMarkdown == false)
        #expect(captured?.text == "init")
        #expect(captured?.chatMessages?.first?.content.contains("dictionary") == true)
        #expect(captured?.chatMessages?.first?.content.contains(TranslationRequestContext.markdownPromptAddendum) == false)
        #expect(captured?.chatMessages?.last?.content.contains("\"\"\"init\"\"\"") == true)
    }

    @Test func keepsUIAndLLMModeConsistentWhenCleanedCommentLooksLikeMarkdownList() async {
        let env = LanguageDefaultsScope(source: "en", target: "zh-Hans")
        defer { env.restore() }

        let capture = CapturedRequestStore()
        let autoLLM = CapturingLLMProvider(id: "auto-llm", store: capture)
        let onDemandLLM = CapturingLLMProvider(id: "ondemand-llm", store: capture)
        let coordinator = makeCoordinator(
            providers: [autoLLM, onDemandLLM],
            onDemand: ["ondemand-llm"]
        )

        coordinator.translate("// 1. Hello world.")
        #expect(await eventually { isCompleted(coordinator.providerStates["auto-llm"]) })

        // Cleaned text `"1. Hello world."` matches Markdown ordered-list heuristics,
        // yet UI and LLM must both honor `sourceIsMarkdown == false` without splitting modes.
        #expect(!coordinator.sourceIsMarkdown)
        #expect(coordinator.sourceText == "1. Hello world.")
        #expect(coordinator.currentQueryMode == .sentence)
        #expect(coordinator.effectiveQueryMode(for: autoLLM) == .sentence)
        #expect(coordinator.effectiveQueryMode(for: onDemandLLM) == .sentence)

        let autoRequest = await capture.last(for: "auto-llm")
        #expect(autoRequest?.sourceIsMarkdown == false)
        #expect(autoRequest?.text == "1. Hello world.")
        #expect(autoRequest?.chatMessages?.first?.content.contains("four-section") == true)
        #expect(autoRequest?.chatMessages?.first?.content.contains(TranslationRequestContext.markdownPromptAddendum) == false)

        // On-demand launch must also use `sourceIsMarkdown` directly instead of re-running Markdown detection.
        coordinator.translateProvider(onDemandLLM)
        #expect(await eventually { isCompleted(coordinator.providerStates["ondemand-llm"]) })

        let onDemandRequest = await capture.last(for: "ondemand-llm")
        #expect(onDemandRequest?.sourceIsMarkdown == false)
        #expect(onDemandRequest?.text == "1. Hello world.")
        #expect(onDemandRequest?.chatMessages?.first?.content.contains("four-section") == true)
        #expect(onDemandRequest?.chatMessages?.first?.content.contains(TranslationRequestContext.markdownPromptAddendum) == false)
    }

    @Test func fallsBackToCustomSystemPromptPerProvider() async {
        let env = LanguageDefaultsScope(source: "en", target: "zh-Hans")
        defer { env.restore() }

        let capture = CapturedRequestStore()
        let defaultLLM = CapturingLLMProvider(id: "default-llm", store: capture, customSystemPrompt: nil)
        let customLLM = CapturingLLMProvider(
            id: "custom-llm",
            store: capture,
            customSystemPrompt: "Translate to {targetLang} in pirate speak."
        )
        let coordinator = makeCoordinator(providers: [defaultLLM, customLLM])

        coordinator.translate("\"raven\"")
        #expect(await eventually { coordinator.allFinished })

        #expect(coordinator.currentQueryMode == .dictionary)
        #expect(coordinator.effectiveQueryMode(for: defaultLLM) == .dictionary)
        #expect(coordinator.effectiveQueryMode(for: customLLM) == .translation)

        let defaultMessages = await capture.last(for: "default-llm")?.chatMessages
        #expect(defaultMessages?.first?.content.contains("dictionary") == true)

        let customMessages = await capture.last(for: "custom-llm")?.chatMessages
        #expect(customMessages == [
            AIChatMessage(role: .system, content: "Translate to Simplified Chinese in pirate speak."),
            AIChatMessage(role: .user, content: "\"raven\""),
        ])
    }

    @Test func mixedTraditionalAndLLMRunInParallelWithModelSlots() async {
        let env = LanguageDefaultsScope(source: "en", target: "zh-Hans")
        defer { env.restore() }

        let capture = CapturedRequestStore()
        let traditional = CapturingTraditionalProvider(id: "deepl", store: capture)
        let multiModelLLM = CapturingLLMProvider(
            id: "openai-multi",
            models: ["gpt-4o-mini", "o3-mini"],
            store: capture
        )
        let coordinator = makeCoordinator(providers: [traditional, multiModelLLM])

        coordinator.translate("raven")
        #expect(await eventually { coordinator.allFinished })

        #expect(coordinator.activeSlots.map(\.id) == ["deepl", "openai-multi:gpt-4o-mini", "openai-multi:o3-mini"])
        #expect(coordinator.effectiveQueryMode(for: traditional) == .translation)
        #expect(coordinator.effectiveQueryMode(for: coordinator.activeSlots[1]) == .dictionary)
        #expect(coordinator.effectiveQueryMode(for: coordinator.activeSlots[2]) == .dictionary)

        #expect(await capture.last(for: "deepl")?.chatMessages == nil)
        #expect(await capture.last(for: "openai-multi:gpt-4o-mini")?.chatMessages?.first?.content.contains("dictionary") == true)
        #expect(await capture.last(for: "openai-multi:o3-mini")?.chatMessages?.first?.content.contains("dictionary") == true)
    }

    // MARK: - M4 StreamTextPipeline & Stop Semantics

    @Test func stopDuringStreamingLocksPartialTextAndAllowsCopyAndRetry() async {
        let env = LanguageDefaultsScope(source: "en", target: "zh-Hans")
        defer { env.restore() }

        let factory = SequencedStreamProviderFactory()
        let provider = factory.makeProvider(id: "stream-llm")
        let coordinator = makeCoordinator(providers: [provider], streamThrottleInterval: .milliseconds(20))

        coordinator.translate("hello world")
        let first = await eventuallyStream(factory, index: 0)
        #expect(first != nil)
        first?.yield(.content("Partial answer"))

        #expect(await eventually { coordinator.providerStates["stream-llm"] == .streaming(partial: "Partial answer") })
        #expect(coordinator.canStopProvider("stream-llm"))
        #expect(!coordinator.allFinished)

        coordinator.stopProvider("stream-llm")

        // Terminal lock is immediate and preserves partial text.
        #expect(coordinator.providerStates["stream-llm"] == .stopped(partial: "Partial answer"))
        #expect(coordinator.providerStates["stream-llm"]?.copyableText == "Partial answer")
        #expect(coordinator.providerStates["stream-llm"]?.isStopped == true)
        #expect(!coordinator.canStopProvider("stream-llm"))
        #expect(coordinator.allFinished)

        // Late chunks or cancellation errors after stop must not overwrite `.stopped`.
        first?.yield(.content(" late trailing chunk"))
        first?.finish(throwing: CancellationError())
        try? await Task.sleep(for: .milliseconds(40))
        #expect(coordinator.providerStates["stream-llm"] == .stopped(partial: "Partial answer"))

        // Stopped provider can be retried cleanly to completion.
        coordinator.retryProvider(provider)
        let second = await eventuallyStream(factory, index: 1)
        #expect(second != nil)
        second?.yield(.content("Complete answer"))
        second?.finish()

        #expect(await eventually { coordinator.providerStates["stream-llm"] == .completed(text: "Complete answer") })
        #expect(coordinator.allFinished)
    }

    @Test func stopBeforeFirstContentResetsToAwaitingUserAndClearsUnfinishedReasoning() async {
        let prevReasoning = Defaults[.reasoningDisplay]
        Defaults[.reasoningDisplay] = .status
        defer { Defaults[.reasoningDisplay] = prevReasoning }

        let factory = SequencedStreamProviderFactory()
        let provider = factory.makeProvider(id: "thinking-llm", supportsReasoning: true)
        let coordinator = makeCoordinator(providers: [provider], streamThrottleInterval: .milliseconds(20))

        coordinator.translate("hello")
        let stream = await eventuallyStream(factory, index: 0)
        stream?.yield(.reasoning("still thinking..."))

        #expect(await eventually { coordinator.providerReasoning["thinking-llm"]?.text == "still thinking..." })
        #expect(coordinator.providerStates["thinking-llm"] == .translating)
        #expect(coordinator.canStopProvider("thinking-llm"))

        coordinator.stopProvider("thinking-llm")

        #expect(coordinator.providerStates["thinking-llm"] == .awaitingUser)
        #expect(coordinator.providerReasoning["thinking-llm"] == nil)
        #expect(coordinator.allFinished)
    }

    @Test func sanitizesTerminalStopTokensAndExtraneousQuotesOnCompletion() async {
        let env = LanguageDefaultsScope(source: "en", target: "zh-Hans")
        defer { env.restore() }

        let factory = SequencedStreamProviderFactory()
        let provider = factory.makeProvider(id: "sanitize-llm")
        let coordinator = makeCoordinator(providers: [provider], streamThrottleInterval: .milliseconds(200))

        coordinator.translate("hello world")
        let stream = await eventuallyStream(factory, index: 0)
        // Multiple rapid deltas inside one throttle window + extraneous quotes and `</s>` token.
        stream?.yield(.content("\"你好"))
        stream?.yield(.content("世界\"</s>"))
        stream?.finish()

        #expect(await eventually { isCompleted(coordinator.providerStates["sanitize-llm"]) })
        #expect(coordinator.providerStates["sanitize-llm"] == .completed(text: "你好世界"))
    }

    @Test func sessionSnapshotPreservesStoppedStateAndQueryRouteAcrossRestore() async {
        let env = LanguageDefaultsScope(source: "en", target: "zh-Hans")
        defer { env.restore() }

        let factory = SequencedStreamProviderFactory()
        let stoppedProvider = factory.makeProvider(id: "stopped-llm")
        let capture = CapturedRequestStore()
        let onDemandLLM = CapturingLLMProvider(id: "ondemand-llm", store: capture)

        let registry = TranslationProviderRegistry(
            providers: [stoppedProvider, onDemandLLM],
            enabledProviderIDs: { ["stopped-llm", "ondemand-llm"] },
            providerOrder: { ["stopped-llm", "ondemand-llm"] },
            onDemandProviderIDs: { ["ondemand-llm"] }
        )
        let coordinator = TranslationCoordinator(
            permissionManager: PipelineTestPermissions(),
            registry: registry,
            resolveSmart: { .manualInput },
            restoresLastResultOnEmptySmart: { true },
            streamThrottleInterval: .milliseconds(20)
        )

        coordinator.translate("raven")
        let stream = await eventuallyStream(factory, index: 0)
        stream?.yield(.content("发音: /ˈreɪvən/"))
        #expect(await eventually { coordinator.providerStates["stopped-llm"] == .streaming(partial: "发音: /ˈreɪvən/") })

        coordinator.stopProvider("stopped-llm")
        #expect(coordinator.providerStates["stopped-llm"] == .stopped(partial: "发音: /ˈreɪvən/"))
        #expect(coordinator.currentQueryMode == .dictionary)

        coordinator.dismiss()
        #expect(coordinator.currentQueryRoute == nil)
        #expect(!coordinator.sourceIsMarkdown)

        let outcome = await coordinator.translateSmart()
        #expect(outcome == .restoredLastResult)
        #expect(coordinator.isRestoredSession)
        #expect(coordinator.currentQueryMode == .dictionary)
        #expect(coordinator.dictionaryHeadword == "raven")
        #expect(coordinator.providerStates["stopped-llm"] == .stopped(partial: "发音: /ˈreɪvən/"))
        #expect(coordinator.providerStates["ondemand-llm"] == .awaitingUser)

        // Running the restored on-demand LLM still receives the restored dictionary route.
        coordinator.translateProvider(onDemandLLM)
        #expect(await eventually { isCompleted(coordinator.providerStates["ondemand-llm"]) })
        #expect(await capture.last(for: "ondemand-llm")?.chatMessages?.first?.content.contains("dictionary") == true)
    }

    // MARK: - Helpers

    private func makeCoordinator(
        providers: [any TranslationProvider],
        onDemand: Set<String> = [],
        settings: TranslationCoordinator.QuerySettings = .init(
            preprocessing: .default,
            routing: .init()
        ),
        streamThrottleInterval: Duration = .milliseconds(20)
    ) -> TranslationCoordinator {
        makeCoordinator(
            providers: providers,
            onDemand: onDemand,
            settingsProvider: { settings },
            streamThrottleInterval: streamThrottleInterval
        )
    }

    private func makeCoordinator(
        providers: [any TranslationProvider],
        onDemand: Set<String> = [],
        settingsProvider: @escaping @MainActor () -> TranslationCoordinator.QuerySettings,
        streamThrottleInterval: Duration = .milliseconds(20)
    ) -> TranslationCoordinator {
        let ids = Set(providers.map(\.id))
        let order = providers.map(\.id)
        let registry = TranslationProviderRegistry(
            providers: providers,
            enabledProviderIDs: { ids },
            providerOrder: { order },
            onDemandProviderIDs: { onDemand }
        )
        return TranslationCoordinator(
            permissionManager: PipelineTestPermissions(),
            registry: registry,
            querySettings: settingsProvider,
            streamThrottleInterval: streamThrottleInterval
        )
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<150 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    private func eventuallyStream(
        _ factory: SequencedStreamProviderFactory,
        index: Int
    ) async -> AsyncThrowingStream<TranslationStreamEvent, Error>.Continuation? {
        for _ in 0..<150 {
            if let continuation = factory.continuation(at: index) {
                return continuation
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    private func isCompleted(_ state: TranslationCoordinator.ProviderState?) -> Bool {
        if case .some(.completed) = state { return true }
        return false
    }
}

// MARK: - Test Doubles

@MainActor
private struct LanguageDefaultsScope {
    let previousSource: String
    let previousTarget: String
    let previousFavorites: [String]

    init(source: String, target: String) {
        previousSource = Defaults[.sourceLanguage]
        previousTarget = Defaults[.targetLanguage]
        previousFavorites = Defaults[.favoriteTargetLanguages]
        Defaults[.sourceLanguage] = source
        Defaults[.targetLanguage] = target
        Defaults[.favoriteTargetLanguages] = SupportedLanguages.defaultTargetCodes
    }

    func restore() {
        Defaults[.sourceLanguage] = previousSource
        Defaults[.targetLanguage] = previousTarget
        Defaults[.favoriteTargetLanguages] = previousFavorites
    }
}

@MainActor
private final class PipelineTestPermissions: PermissionChecking {
    let isAccessibilityGranted = true
    let isScreenRecordingGranted = true
}

private struct CapturedRequest: Sendable, Equatable {
    let text: String
    let sourceLang: String?
    let targetLang: String
    let sourceIsMarkdown: Bool
    let chatMessages: [AIChatMessage]?
}

private actor CapturedRequestStore {
    private var records: [String: [CapturedRequest]] = [:]

    func record(_ request: CapturedRequest, for slot: String) {
        records[slot, default: []].append(request)
    }

    func last(for slot: String) -> CapturedRequest? {
        records[slot]?.last
    }
}

private struct CapturingLLMProvider: TranslationProvider {
    let id: String
    var models: [String] = []
    let store: CapturedRequestStore
    var customSystemPrompt: String? = nil

    var displayName: String { id }
    let iconSystemName = "sparkles"
    let category: ProviderCategory = .llm
    let supportsStreaming = true
    let isAvailable = true
    var activeModels: [String] { models }
    @MainActor var isConfigured: Bool { true }

    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String
    ) -> AsyncThrowingStream<TranslationStreamEvent, Error> {
        captureAndReply(slot: id, text: text, from: sourceLang, to: targetLang)
    }

    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String,
        model: String
    ) -> AsyncThrowingStream<TranslationStreamEvent, Error> {
        captureAndReply(slot: "\(id):\(model)", text: text, from: sourceLang, to: targetLang)
    }

    @MainActor func makeSettingsView() -> AnyView { AnyView(EmptyView()) }

    private func captureAndReply(
        slot: String,
        text: String,
        from sourceLang: String?,
        to targetLang: String
    ) -> AsyncThrowingStream<TranslationStreamEvent, Error> {
        let isMarkdown = TranslationRequestContext.sourceIsMarkdown
        let chatMessages = TranslationRequestContext.chatMessages
        return singleResultStream {
            await store.record(
                CapturedRequest(
                    text: text,
                    sourceLang: sourceLang,
                    targetLang: targetLang,
                    sourceIsMarkdown: isMarkdown,
                    chatMessages: chatMessages
                ),
                for: slot
            )
            return "ok:\(slot)"
        }
    }
}

private struct CapturingTraditionalProvider: TranslationProvider {
    let id: String
    let store: CapturedRequestStore

    var displayName: String { id }
    let iconSystemName = "globe"
    let category: ProviderCategory = .traditional
    let supportsStreaming = false
    let isAvailable = true
    @MainActor var isConfigured: Bool { true }

    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String
    ) -> AsyncThrowingStream<TranslationStreamEvent, Error> {
        let isMarkdown = TranslationRequestContext.sourceIsMarkdown
        let chatMessages = TranslationRequestContext.chatMessages
        return singleResultStream {
            await store.record(
                CapturedRequest(
                    text: text,
                    sourceLang: sourceLang,
                    targetLang: targetLang,
                    sourceIsMarkdown: isMarkdown,
                    chatMessages: chatMessages
                ),
                for: id
            )
            return "trad:\(text)"
        }
    }

    @MainActor func makeSettingsView() -> AnyView { AnyView(EmptyView()) }
}

@MainActor
private final class SequencedStreamProviderFactory {
    private var continuations: [AsyncThrowingStream<TranslationStreamEvent, Error>.Continuation] = []

    func continuation(at index: Int) -> AsyncThrowingStream<TranslationStreamEvent, Error>.Continuation? {
        guard continuations.indices.contains(index) else { return nil }
        return continuations[index]
    }

    func makeProvider(id: String, supportsReasoning: Bool = false) -> SequencedStreamProvider {
        SequencedStreamProvider(id: id, supportsReasoning: supportsReasoning) { [weak self] continuation in
            Task { @MainActor in
                self?.continuations.append(continuation)
            }
        }
    }
}

private struct SequencedStreamProvider: TranslationProvider {
    let id: String
    let supportsReasoning: Bool
    let onStreamCreated: @Sendable (AsyncThrowingStream<TranslationStreamEvent, Error>.Continuation) -> Void

    var displayName: String { id }
    let iconSystemName = "brain"
    let category: ProviderCategory = .llm
    let supportsStreaming = true
    let isAvailable = true
    @MainActor var isConfigured: Bool { true }

    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String
    ) -> AsyncThrowingStream<TranslationStreamEvent, Error> {
        let (stream, continuation) = AsyncThrowingStream<TranslationStreamEvent, Error>.makeStream()
        onStreamCreated(continuation)
        return stream
    }

    @MainActor func makeSettingsView() -> AnyView { AnyView(EmptyView()) }
}
