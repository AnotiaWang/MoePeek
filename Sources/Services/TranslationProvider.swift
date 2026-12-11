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

protocol ReasoningTranslationProvider: ParallelModelProvider {
    var systemPromptKey: Defaults.Key<String> { get }
}

extension ReasoningTranslationProvider {
    var supportsReasoning: Bool { true }
    var customSystemPrompt: String? {
        PromptBuilder.effectiveCustomSystemPrompt(stored: Defaults[systemPromptKey])
    }
    var reasoningEffortKey: Defaults.Key<ReasoningEffort> {
        .init("provider_\(id)_reasoningEffort", default: .default)
    }
}

func openAIChatBody(
    model: String,
    messages: [AIChatMessage],
    effort: ReasoningEffort,
    stream: Bool = true
) -> [String: Any] {
    var body: [String: Any] = [
        "model": model,
        "stream": stream,
        "messages": messages.map(\.dictionaryValue),
    ]
    if effort != .default { body["reasoning_effort"] = effort.rawValue }
    return body
}

func openAIChatBody(
    model: String,
    systemPrompt: String,
    text: String,
    effort: ReasoningEffort,
    stream: Bool = true
) -> [String: Any] {
    openAIChatBody(
        model: model,
        messages: [
            AIChatMessage(role: .system, content: systemPrompt),
            AIChatMessage(role: .user, content: text),
        ],
        effort: effort,
        stream: stream
    )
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
    /// Whether this provider accepts structured multi-turn AI prompts (`dictionary` / `sentence` / `translation`).
    var supportsStructuredAIPrompts: Bool { get }
    /// User-customized system prompt template when changed away from the default, or `nil` when default is active.
    var customSystemPrompt: String? { get }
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
    var supportsStructuredAIPrompts: Bool { category == .llm || category == .custom }
    var customSystemPrompt: String? { nil }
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
    var supportsStructuredAIPrompts: Bool { inner.supportsStructuredAIPrompts }
    var customSystemPrompt: String? { inner.customSystemPrompt }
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

enum OpenAITransportLimits {
    static let maxErrorBodyBytes = 64 * 1024
    static let maxFallbackJSONBytes = 4 * 1024 * 1024
}

private enum SniffedOpenAIResponseMode {
    case undecided
    case sse
    case json
}

extension TranslationProvider {
    /// Stream an OpenAI-compatible SSE response, validating HTTP status and `Content-Type`,
    /// automatically falling back to non-streaming `application/json` responses, and surfacing
    /// malformed SSE frames as `StreamTransportError.malformedSSEFrame` for `StreamTextPipeline`.
    func streamOpenAISSE(
        _ bytes: URLSession.AsyncBytes,
        response: URLResponse,
        to continuation: AsyncThrowingStream<TranslationStreamEvent, Error>.Continuation,
        maxFallbackJSONBytes: Int = OpenAITransportLimits.maxFallbackJSONBytes
    ) async throws {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw TranslationError.invalidResponse
        }
        guard httpResponse.statusCode == 200 else {
            let (errorData, _) = try await collectBytes(bytes, limit: OpenAITransportLimits.maxErrorBodyBytes)
            let message: String
            if let decoded = try? JSONDecoder().decode(OpenAIInlineErrorResponse.self, from: errorData),
               !decoded.error.message.isEmpty {
                message = decoded.error.message
            } else {
                message = String(data: errorData, encoding: .utf8) ?? ""
            }
            throw TranslationError.apiError(statusCode: httpResponse.statusCode, message: message)
        }

        let rawContentType = httpResponse.value(forHTTPHeaderField: "Content-Type")
        let mimeType = rawContentType?
            .split(separator: ";", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        switch mimeType {
        case "text/event-stream":
            try await consumeOpenAISSELines(bytes, to: continuation)
        case let type? where type == "application/json" || type == "application/problem+json" || type.hasSuffix("+json"):
            let (data, exceededLimit) = try await collectBytes(bytes, limit: maxFallbackJSONBytes)
            if exceededLimit {
                throw StreamTransportError.invalidJSONPayload(
                    detail: "Response exceeded \(maxFallbackJSONBytes) bytes"
                )
            }
            try emitOpenAINonStreamingJSON(data, to: continuation)
        case nil, "", "text/plain", "application/octet-stream":
            try await consumeSniffedOpenAIResponse(
                bytes,
                rawContentType: rawContentType,
                maxFallbackJSONBytes: maxFallbackJSONBytes,
                to: continuation
            )
        case let unexpected?:
            throw StreamTransportError.unexpectedContentType(rawContentType ?? unexpected)
        }
    }

    private func consumeOpenAISSELines(
        _ bytes: URLSession.AsyncBytes,
        to continuation: AsyncThrowingStream<TranslationStreamEvent, Error>.Continuation
    ) async throws {
        for try await line in bytes.lines {
            guard !Task.isCancelled else { break }
            guard try processOpenAISSELine(line, to: continuation) else {
                break
            }
        }
    }

    private func consumeSniffedOpenAIResponse(
        _ bytes: URLSession.AsyncBytes,
        rawContentType: String?,
        maxFallbackJSONBytes: Int,
        to continuation: AsyncThrowingStream<TranslationStreamEvent, Error>.Continuation
    ) async throws {
        var mode: SniffedOpenAIResponseMode = .undecided
        var jsonBuffer = ""

        for try await line in bytes.lines {
            guard !Task.isCancelled else { break }

            switch mode {
            case .undecided:
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                if trimmed.hasPrefix("data:") || trimmed.hasPrefix("event:") || trimmed.hasPrefix(":") {
                    mode = .sse
                    guard try processOpenAISSELine(line, to: continuation) else {
                        return
                    }
                } else if trimmed.hasPrefix("{") {
                    mode = .json
                    if line.utf8.count > maxFallbackJSONBytes {
                        throw StreamTransportError.invalidJSONPayload(
                            detail: "Response exceeded \(maxFallbackJSONBytes) bytes"
                        )
                    }
                    jsonBuffer = line
                } else {
                    throw StreamTransportError.unexpectedContentType(rawContentType ?? "unknown")
                }

            case .sse:
                guard try processOpenAISSELine(line, to: continuation) else {
                    return
                }

            case .json:
                let nextCount = jsonBuffer.utf8.count + 1 + line.utf8.count
                if nextCount > maxFallbackJSONBytes {
                    throw StreamTransportError.invalidJSONPayload(
                        detail: "Response exceeded \(maxFallbackJSONBytes) bytes"
                    )
                }
                jsonBuffer.append("\n")
                jsonBuffer.append(line)
            }
        }

        if mode == .json, !Task.isCancelled {
            try emitOpenAINonStreamingJSON(Data(jsonBuffer.utf8), to: continuation)
        }
    }

    /// Processes a single SSE line. Returns `true` to continue reading or `false` to finish cleanly.
    private func processOpenAISSELine(
        _ line: String,
        to continuation: AsyncThrowingStream<TranslationStreamEvent, Error>.Continuation
    ) throws -> Bool {
        guard line.hasPrefix("data:") else { return true }
        var payloadSlice = line.dropFirst(5)
        if payloadSlice.first == " " {
            payloadSlice = payloadSlice.dropFirst()
        }
        let payload = payloadSlice.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !payload.isEmpty else { return true }
        if payload == "[DONE]" { return false }

        let parsed = try OpenAISSEChunk.parsedEvents(in: payload)
        for event in parsed.events {
            continuation.yield(event)
        }
        if parsed.hitOutputLimit {
            throw TranslationError.outputTokenLimitReached
        }
        return true
    }

    private func emitOpenAINonStreamingJSON(
        _ data: Data,
        to continuation: AsyncThrowingStream<TranslationStreamEvent, Error>.Continuation
    ) throws {
        let parsed = try OpenAIChatCompletionResponse.events(in: data)
        for event in parsed.events {
            continuation.yield(event)
        }
        if parsed.hitOutputLimit {
            throw TranslationError.outputTokenLimitReached
        }
    }

    private func collectBytes(
        _ bytes: URLSession.AsyncBytes,
        limit: Int
    ) async throws -> (data: Data, exceededLimit: Bool) {
        var data = Data()
        for try await byte in bytes {
            guard !Task.isCancelled else { break }
            if data.count >= limit {
                return (data, true)
            }
            data.append(byte)
        }
        return (data, false)
    }
}

// MARK: - Shared SSE Models

private struct OpenAIInlineErrorResponse: Decodable, Sendable {
    let error: ErrorBody

    struct ErrorBody: Decodable, Sendable {
        let message: String
    }
}

/// OpenAI-compatible non-streaming chat completion payload used for `application/json` auto-fallback.
struct OpenAIChatCompletionResponse: Decodable, Sendable {
    let choices: [Choice]

    struct Choice: Decodable, Sendable {
        let message: OpenAISSEChunk.Delta?
        let finishReason: String?

        private enum CodingKeys: String, CodingKey {
            case message
            case finishReason = "finish_reason"
        }
    }

    static func events(in data: Data) throws -> (events: [TranslationStreamEvent], hitOutputLimit: Bool) {
        if let inlineError = try? JSONDecoder().decode(OpenAIInlineErrorResponse.self, from: data),
           !inlineError.error.message.isEmpty {
            throw TranslationError.apiError(statusCode: 200, message: inlineError.error.message)
        }

        let response: Self
        do {
            response = try JSONDecoder().decode(Self.self, from: data)
        } catch {
            let preview = String((String(data: data, encoding: .utf8) ?? "").prefix(200))
            throw StreamTransportError.invalidJSONPayload(detail: preview)
        }

        guard let choice = response.choices.first else {
            return ([], false)
        }

        var events: [TranslationStreamEvent] = []
        if let message = choice.message {
            events.append(contentsOf: message.reasoning.map(TranslationStreamEvent.reasoning))
            if let content = message.content, !content.isEmpty {
                events.append(.content(content))
            }
        }
        return (events, choice.finishReason == "length")
    }
}

/// OpenAI-compatible SSE chunk format used by streaming providers (OpenAI, Ollama, etc.).
struct OpenAISSEChunk: Decodable, Sendable {
    let choices: [Choice]?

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

    static func parsedEvents(in payload: String) throws -> (events: [TranslationStreamEvent], hitOutputLimit: Bool) {
        let data = Data(payload.utf8)
        if let inlineError = try? JSONDecoder().decode(OpenAIInlineErrorResponse.self, from: data),
           !inlineError.error.message.isEmpty {
            throw TranslationError.apiError(statusCode: 200, message: inlineError.error.message)
        }
        let chunk: Self
        do {
            chunk = try JSONDecoder().decode(Self.self, from: data)
        } catch {
            throw StreamTransportError.malformedSSEFrame(detail: String(payload.prefix(200)))
        }
        guard let choice = chunk.choices?.first else { return ([], false) }
        var events: [TranslationStreamEvent] = []
        if let delta = choice.delta {
            events.append(contentsOf: delta.reasoning.map(TranslationStreamEvent.reasoning))
            if let content = delta.content, !content.isEmpty {
                events.append(.content(content))
            }
        }
        return (events, choice.finishReason == "length")
    }

    static func events(in payload: String) throws -> [TranslationStreamEvent] {
        let parsed = try parsedEvents(in: payload)
        if parsed.hitOutputLimit {
            throw TranslationError.outputTokenLimitReached
        }
        return parsed.events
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
