import Defaults
import Foundation
import SwiftUI

enum TranslationStreamEvent: Sendable, Equatable {
    case reasoning(String)
    case content(String)
}

enum ReasoningEffort: String, CaseIterable, Defaults.Serializable {
    case `default`, minimal, low, medium, high

    var anthropicBudget: Int? {
        switch self {
        case .default: nil
        case .minimal: 1024
        case .low: 2048
        case .medium: 4096
        case .high: 8192
        }
    }

    func timeout(default ordinaryTimeout: TimeInterval) -> TimeInterval {
        self == .default ? ordinaryTimeout : 120
    }
}

protocol ReasoningTranslationProvider: ParallelModelProvider {}

extension ReasoningTranslationProvider {
    var supportsReasoning: Bool { true }
    var reasoningEffortKey: Defaults.Key<ReasoningEffort> {
        .init("provider_\(id)_reasoningEffort", default: .default)
    }
}

func openAIChatBody(model: String, systemPrompt: String, text: String, effort: ReasoningEffort) -> [String: Any] {
    var body: [String: Any] = [
        "model": model,
        "stream": true,
        "messages": [
            ["role": "system", "content": systemPrompt],
            ["role": "user", "content": text],
        ],
    ]
    if effort != .default { body["reasoning_effort"] = effort.rawValue }
    return body
}

// MARK: - Provider Category

enum ProviderCategory: String, CaseIterable {
    case freeTranslation, traditional, llm, custom, system

    var displayName: String {
        switch self {
        case .freeTranslation: String(localized: "Free Translation")
        case .llm: String(localized: "LLM Services")
        case .traditional: String(localized: "Translation APIs")
        case .custom: String(localized: "Custom")
        case .system: String(localized: "System")
        }
    }
}

/// Plugin protocol for translation backends. Each provider is self-contained:
/// owns its translation logic, settings UI, and configuration storage.
protocol TranslationProvider: Sendable {
    /// Unique identifier used for Defaults/Keychain namespacing, e.g. "openai", "apple".
    var id: String { get }
    /// Provider-level identifier used for shared settings across model slots.
    var configurationID: String { get }
    /// Display name shown in UI.
    var displayName: String { get }
    /// SF Symbol icon name (fallback when iconAssetName is nil).
    var iconSystemName: String { get }
    /// Optional asset catalog image name for provider logo (e.g. "OpenRouter").
    /// When non-nil, UI should prefer this over iconSystemName.
    var iconAssetName: String? { get }
    /// Provider category for UI grouping.
    var category: ProviderCategory { get }
    /// Whether this provider supports streaming output.
    var supportsStreaming: Bool { get }
    var supportsReasoning: Bool { get }
    /// Whether this provider is available on the current system.
    var isAvailable: Bool { get }
    /// Whether the provider has been configured (e.g. API key set).
    @MainActor var isConfigured: Bool { get }
    /// Whether the provider can be deleted by the user (e.g. custom providers).
    var isDeletable: Bool { get }

    /// Models explicitly enabled for parallel translation. Empty means single-model (use default).
    var activeModels: [String] { get }

    /// Stream translation results. Non-streaming providers yield the full result at once.
    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String
    ) -> AsyncThrowingStream<TranslationStreamEvent, Error>

    /// Stream translation using a specific model override.
    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String,
        model: String
    ) -> AsyncThrowingStream<TranslationStreamEvent, Error>

    /// Return a settings view for this provider.
    @MainActor func makeSettingsView() -> AnyView
}

// MARK: - Parallel Model Support

/// Maximum number of models that can be enabled for parallel translation per provider.
let maxParallelModels = 20

/// Providers that support parallel multi-model translation.
/// Conforming types get a shared `activeModels` implementation:
/// empty `enabledModels` → single-model mode; non-empty → enabled set ∪ default model.
protocol ParallelModelProvider: TranslationProvider {
    var modelKey: Defaults.Key<String> { get }
    var enabledModelsKey: Defaults.Key<Set<String>> { get }
}

extension ParallelModelProvider {
    var activeModels: [String] {
        let enabled = Defaults[enabledModelsKey]
        guard !enabled.isEmpty else { return [] }
        var all = enabled
        all.insert(Defaults[modelKey])
        return all.sorted()
    }
}

// MARK: - Default Implementation

extension TranslationProvider {
    var supportsReasoning: Bool { false }
    var configurationID: String { id }
    var category: ProviderCategory { .llm }
    var isDeletable: Bool { false }
    var activeModels: [String] { [] }
    var iconAssetName: String? { nil }

    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String,
        model: String
    ) -> AsyncThrowingStream<TranslationStreamEvent, Error> {
        translateStream(text, from: sourceLang, to: targetLang)
    }
}

// MARK: - ModelSlotProvider

/// Wraps a provider to run a specific model. Conforms to `TranslationProvider`,
/// so downstream code (Coordinator, PopupView, ResultCard) needs zero changes.
struct ModelSlotProvider: TranslationProvider {
    let inner: any TranslationProvider
    let modelOverride: String

    var id: String { "\(inner.id):\(modelOverride)" }
    var configurationID: String { inner.configurationID }
    var displayName: String { "\(inner.displayName) · \(modelOverride)" }
    var iconSystemName: String { inner.iconSystemName }
    var iconAssetName: String? { inner.iconAssetName }
    var category: ProviderCategory { inner.category }
    var supportsStreaming: Bool { inner.supportsStreaming }
    var supportsReasoning: Bool { inner.supportsReasoning }
    var isAvailable: Bool { inner.isAvailable }
    @MainActor var isConfigured: Bool { inner.isConfigured }
    // activeModels is intentionally `[]` via the protocol default —
    // a ModelSlotProvider is already a single-model leaf; nesting is not supported.

    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String
    ) -> AsyncThrowingStream<TranslationStreamEvent, Error> {
        inner.translateStream(text, from: sourceLang, to: targetLang, model: modelOverride)
    }

    @MainActor func makeSettingsView() -> AnyView { inner.makeSettingsView() }
}

// MARK: - Shared URLSession (zero-cache)

/// A shared URLSession with caching disabled. Translation API responses are unique
/// per request and should not be cached; using the default URLSession.shared would
/// accumulate up to 25 MB+ of useless cache data over time.
let translationURLSession: URLSession = {
    let config = URLSessionConfiguration.default
    config.urlCache = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    return URLSession(configuration: config)
}()

// MARK: - Non-Streaming Helper

extension TranslationProvider {
    /// Wrap a single-result async translation as a one-shot `AsyncThrowingStream`.
    /// Used by non-streaming providers to avoid duplicating the stream boilerplate.
    func singleResultStream(
        _ operation: @escaping @Sendable () async throws -> String
    ) -> AsyncThrowingStream<TranslationStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let result = try await operation()
                    continuation.yield(.content(result))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

// MARK: - OpenAI-Compatible SSE Streaming Helper

extension TranslationProvider {
    /// Stream an OpenAI-compatible SSE response, validating the HTTP status
    /// and yielding content deltas to the continuation.
    func streamOpenAISSE(
        _ bytes: URLSession.AsyncBytes,
        response: URLResponse,
        to continuation: AsyncThrowingStream<TranslationStreamEvent, Error>.Continuation
    ) async throws {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw TranslationError.invalidResponse
        }
        guard httpResponse.statusCode == 200 else {
            var errorBody = ""
            for try await line in bytes.lines {
                errorBody += line
            }
            throw TranslationError.apiError(statusCode: httpResponse.statusCode, message: errorBody)
        }

        for try await line in bytes.lines {
            guard !Task.isCancelled else { break }

            guard line.hasPrefix("data: ") else { continue }
            let payload = String(line.dropFirst(6))

            if payload == "[DONE]" { break }

            for event in try OpenAISSEChunk.events(in: payload) {
                continuation.yield(event)
            }
        }
    }
}

// MARK: - Shared SSE Models

/// OpenAI-compatible SSE chunk format used by streaming providers (OpenAI, Ollama, etc.).
struct OpenAISSEChunk: Decodable, Sendable {
    let choices: [Choice]

    struct Choice: Decodable, Sendable {
        let delta: Delta?
        let finishReason: String?

        private enum CodingKeys: String, CodingKey {
            case delta
            case finishReason = "finish_reason"
        }
    }

    struct Delta: Decodable, Sendable {
        let content: String?
        let reasoning: [String]

        private enum CodingKeys: String, CodingKey {
            case content, reasoning
            case reasoningContent = "reasoning_content"
            case reasoningDetails = "reasoning_details"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            content = try container.decodeIfPresent(String.self, forKey: .content)
            if let text = [CodingKeys.reasoningContent, .reasoning].lazy
                .compactMap({ try? container.decode(String.self, forKey: $0) })
                .first(where: { !$0.isEmpty }) {
                reasoning = [text]
            } else {
                let details = (try? container.decode([ReasoningDetail].self, forKey: .reasoningDetails)) ?? []
                reasoning = details.compactMap(\.readableText).filter { !$0.isEmpty }
            }
        }

        private struct ReasoningDetail: Decodable {
            let type: String?
            let text: String?
            let summary: String?

            var readableText: String? {
                switch type {
                case "reasoning.text": text
                case "reasoning.summary": summary
                default: nil
                }
            }
        }
    }

    static func events(in payload: String) throws -> [TranslationStreamEvent] {
        let chunk = try? JSONDecoder().decode(Self.self, from: Data(payload.utf8))
        guard let choice = chunk?.choices.first else { return [] }
        if choice.finishReason == "length" { throw TranslationError.outputTokenLimitReached }
        guard let delta = choice.delta else { return [] }
        var events = delta.reasoning.map(TranslationStreamEvent.reasoning)
        if let content = delta.content, !content.isEmpty { events.append(.content(content)) }
        return events
    }
}

// MARK: - Translation Errors

enum TranslationError: LocalizedError {
    case invalidURL
    case invalidResponse
    case missingAPIKey
    case apiError(statusCode: Int, message: String)
    case emptyResult
    case outputTokenLimitReached
    case languageNotInstalled(source: String?, target: String)
    case languageUnsupported(source: String?, target: String)
    case translationSessionFailed

    var errorDescription: String? {
        switch self {
        case .invalidURL: return String(localized: "Invalid API URL")
        case .invalidResponse: return String(localized: "Invalid response from server")
        case .missingAPIKey: return String(localized: "API key not configured. Go to Settings to set it up.")
        case let .apiError(code, msg): return String(localized: "API error (\(code)): \(msg)")
        case .emptyResult: return String(localized: "Translation returned empty result")
        case .outputTokenLimitReached:
            return String(localized: "Translation was cut short by the model’s output token limit.")
        case let .languageNotInstalled(src, tgt):
            let source = src ?? String(localized: "auto")
            return String(localized: "Language pack not downloaded (\(source) → \(tgt)). Download it in Settings or try another provider.")
        case let .languageUnsupported(src, tgt):
            let source = src ?? String(localized: "auto")
            return String(localized: "Language pair not supported (\(source) → \(tgt)). Try another provider.")
        case .translationSessionFailed:
            return String(localized: "Translation session ended unexpectedly. Please try again.")
        }
    }
}
