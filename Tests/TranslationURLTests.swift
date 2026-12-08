import AppKit
import SwiftUI
import Testing
@testable import MoePeek

@MainActor
@Suite(.serialized)
struct TranslationURLTests {
    @Test func openAISSESeparatesReasoningFromContent() throws {
        #expect(try OpenAISSEChunk.events(in: #"{"choices":[{"delta":{"reasoning_content":"one","content":"translated"}}]}"#)
            == [.reasoning("one"), .content("translated")])
        #expect(try OpenAISSEChunk.events(in: #"{"choices":[{"delta":{"reasoning":"two"}}]}"#) == [.reasoning("two")])
        #expect(try OpenAISSEChunk.events(in: #"{"choices":[{"delta":{"reasoning":{"unexpected":true},"content":"answer"}}]}"#)
            == [.content("answer")])
        #expect(try OpenAISSEChunk.events(in: #"{"choices":[{"delta":{"content":""}}]}"#).isEmpty)
    }

    @Test func openRouterUsesReadableReasoningDetailsOnlyAsFallback() throws {
        let details = #"{"choices":[{"delta":{"reasoning":"","reasoning_details":[{"type":"reasoning.text","text":"Thinking "},{"type":"reasoning.encrypted","data":"hidden","text":"also hidden"},{"type":"reasoning.summary","summary":"summary"}],"content":"translation"}}]}"#
        #expect(try OpenAISSEChunk.events(in: details) == [.reasoning("Thinking "), .reasoning("summary"), .content("translation")])

        let duplicate = #"{"choices":[{"delta":{"reasoning":"Thinking","reasoning_details":[{"type":"reasoning.text","text":"Thinking"}]}}]}"#
        #expect(try OpenAISSEChunk.events(in: duplicate) == [.reasoning("Thinking")])
    }

    @Test func reportsProviderOutputTokenLimits() throws {
        let openAIError = #expect(throws: TranslationError.self) {
            try OpenAISSEChunk.events(in: #"{"choices":[{"delta":{},"finish_reason":"length"}]}"#)
        }
        guard case .outputTokenLimitReached? = openAIError else {
            Issue.record("Expected the OpenAI output token limit error")
            return
        }
        #expect(try OpenAISSEChunk.events(in: #"{"choices":[{"delta":{},"finish_reason":"stop"}]}"#).isEmpty)
        let decoder = JSONDecoder()
        let truncated = try decoder.decode(AnthropicSSEEvent.self, from: Data(
            #"{"type":"message_delta","delta":{"stop_reason":"max_tokens"}}"#.utf8
        ))
        let anthropicError = #expect(throws: TranslationError.self) { try truncated.validateStopReason() }
        guard case .outputTokenLimitReached? = anthropicError else {
            Issue.record("Expected the Anthropic output token limit error")
            return
        }
        let complete = try decoder.decode(AnthropicSSEEvent.self, from: Data(
            #"{"type":"message_delta","delta":{"stop_reason":"end_turn"}}"#.utf8
        ))
        try complete.validateStopReason()
    }

    @Test func anthropicSSESeparatesThinkingFromText() throws {
        let decoder = JSONDecoder()
        let reasoning = try decoder.decode(AnthropicSSEEvent.self, from: Data(
            #"{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"checking"}}"#.utf8
        ))
        let content = try decoder.decode(AnthropicSSEEvent.self, from: Data(
            #"{"type":"content_block_delta","delta":{"type":"text_delta","text":"translation"}}"#.utf8
        ))
        #expect(reasoning.translationEvent == .reasoning("checking"))
        #expect(content.translationEvent == .content("translation"))
    }

    @Test(arguments: ReasoningEffort.allCases)
    func reasoningEffortMapsToRequestBody(effort: ReasoningEffort) {
        let chat = openAIChatBody(model: "model", systemPrompt: "prompt", text: "text", effort: effort)
        let anthropic = AnthropicProvider.requestBody(model: "model", systemPrompt: "prompt", text: "text", maxTokens: 4096, effort: effort)
        #expect(chat["reasoning_effort"] as? String == (effort == .default ? nil : effort.rawValue))
        #expect(anthropic["temperature"] == nil)
        if effort == .default {
            #expect(anthropic["thinking"] == nil)
            #expect(anthropic["max_tokens"] as? Int == 4096)
            #expect(effort.timeout(default: 30) == 30)
        } else {
            let thinking = anthropic["thinking"] as? [String: Any]
            #expect(thinking?["type"] as? String == "enabled")
            #expect(thinking?["budget_tokens"] as? Int == effort.anthropicBudget)
            #expect(anthropic["max_tokens"] as? Int == 4096 + (effort.anthropicBudget ?? 0))
            #expect(effort.timeout(default: 30) > 30)
        }
    }

    @Test func clampsThinkingHeadroomToTheModelOutputLimit() {
        for (model, limit) in [("claude-opus-4-1-20250805", 32_000), ("claude-sonnet-4-5", 64_000), ("claude-opus-4-7", 128_000)] {
            let body = AnthropicProvider.requestBody(model: model, systemPrompt: "prompt", text: "text", maxTokens: Int.max, effort: .high)
            #expect(body["max_tokens"] as? Int == limit)
        }
    }

    @Test(arguments: ["claude-opus-4-7", "claude-opus-4-8", "claude-opus-4-6", "claude-sonnet-4-6", "claude-sonnet-5-5", "claude-mythos-preview"])
    func usesAdaptiveThinkingOnSupportedClaudeModels(model: String) {
        for (effort, expected) in [(ReasoningEffort.minimal, "low"), (.low, "low"), (.medium, "medium"), (.high, "high")] {
            let body = AnthropicProvider.requestBody(model: model, systemPrompt: "prompt", text: "text", maxTokens: 4096, effort: effort)
            #expect(body["thinking"] as? [String: String] == ["type": "adaptive", "display": "summarized"])
            #expect(body["output_config"] as? [String: String] == ["effort": expected])
        }
        let defaults = AnthropicProvider.requestBody(model: model, systemPrompt: "prompt", text: "text", maxTokens: 4096, effort: .default)
        #expect(defaults["thinking"] == nil)
        #expect(defaults["output_config"] == nil)
    }

    @Test(arguments: [
        "Hello & goodbye? 100% + # = 中文🙂\nSecond line",
        "https://example.test/?a=1&b=2#section",
        "Keep the literal %20 and %26 sequences",
    ])
    func externalURLPreservesSelectedText(_ text: String) throws {
        let delegate = makeDelegate()
        defer { delegate.panelController.dismiss() }
        var components = URLComponents(string: "mopeek://translate")!
        components.queryItems = [URLQueryItem(name: "text", value: text)]

        delegate.application(NSApplication.shared, open: [try #require(components.url)])

        #expect(delegate.coordinator.sourceText == text)
        #expect(delegate.coordinator.activeSlots.map(\.id) == ["url-test"])
        #expect(delegate.panelController.isVisible)
    }

    @Test(arguments: [
        "https://translate?text=hello",
        "mopeek://settings?text=hello",
        "mopeek://translate",
        "mopeek://translate?text=",
    ])
    func unrelatedOrEmptyURLsLeaveTheCurrentTranslationAlone(_ rawURL: String) throws {
        let delegate = makeDelegate()
        defer { delegate.panelController.dismiss() }
        delegate.coordinator.translate("Existing translation")
        let generation = delegate.coordinator.translationGeneration

        delegate.application(NSApplication.shared, open: [try #require(URL(string: rawURL))])

        #expect(delegate.coordinator.sourceText == "Existing translation")
        #expect(delegate.coordinator.translationGeneration == generation)
        #expect(!delegate.panelController.isVisible)
    }

    private func makeDelegate() -> AppDelegate {
        let registry = TranslationProviderRegistry(
            providers: [URLTestProvider()],
            enabledProviderIDs: { ["url-test"] },
            providerOrder: { [] },
            onDemandProviderIDs: { [] }
        )
        let delegate = AppDelegate()
        delegate.coordinator = TranslationCoordinator(permissionManager: URLTestPermissions(), registry: registry)
        delegate.panelController = PopupPanelController(coordinator: delegate.coordinator)
        return delegate
    }
}

private struct URLTestProvider: TranslationProvider {
    let id = "url-test"
    let displayName = "URL Test"
    let iconSystemName = "character.bubble"
    let supportsStreaming = false
    let isAvailable = true
    @MainActor var isConfigured: Bool { true }

    func translateStream(_ text: String, from sourceLang: String?, to targetLang: String) -> AsyncThrowingStream<TranslationStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.content(text))
            continuation.finish()
        }
    }

    @MainActor func makeSettingsView() -> AnyView { AnyView(EmptyView()) }
}

@MainActor
private final class URLTestPermissions: PermissionChecking {
    let isAccessibilityGranted = true
    let isScreenRecordingGranted = true
}
