import Defaults
import Foundation
import SwiftUI

/// Translation provider for Anthropic's Claude API.
/// Uses Anthropic's Messages API which differs from OpenAI-compatible format:
/// - Auth via `x-api-key` header (not Bearer token)
/// - System prompt as top-level `system` field (not in messages array)
/// - `max_tokens` is required
/// - Different SSE event format
struct AnthropicProvider: ReasoningTranslationProvider {
    static let apiVersion = "2023-06-01"

    let id = "anthropic"
    let displayName = "Anthropic"
    let iconSystemName = "brain.filled.head.profile"
    let iconAssetName: String? = "Anthropic"
    var category: ProviderCategory { .llm }
    let supportsStreaming = true
    let isAvailable = true

    // Namespaced Defaults keys
    let baseURLKey = Defaults.Key<String>("provider_anthropic_baseURL", default: "https://api.anthropic.com")
    let apiKeyKey = Defaults.Key<String>("provider_anthropic_apiKey", default: "")
    let modelKey = Defaults.Key<String>("provider_anthropic_model", default: "claude-sonnet-4-5-20250929")
    let enabledModelsKey = Defaults.Key<Set<String>>("provider_anthropic_enabledModels", default: [])
    let systemPromptKey = Defaults.Key<String>(
        "provider_anthropic_systemPrompt",
        default: "Translate the following text to {targetLang}. Only output the translation, nothing else."
    )
    let maxTokensKey = Defaults.Key<Int>("provider_anthropic_maxTokens", default: 4096)

    @MainActor
    var isConfigured: Bool {
        !Defaults[apiKeyKey].isEmpty
    }

    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String
    ) -> AsyncThrowingStream<TranslationStreamEvent, Error> {
        translateStream(text, from: sourceLang, to: targetLang, model: Defaults[modelKey])
    }

    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String,
        model: String
    ) -> AsyncThrowingStream<TranslationStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try buildRequest(text: text, sourceLang: sourceLang, targetLang: targetLang, model: model)
                    let (bytes, response) = try await translationURLSession.bytes(for: request)
                    try await streamAnthropicSSE(bytes, response: response, to: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    @MainActor
    func makeSettingsView() -> AnyView {
        AnyView(AnthropicSettingsView())
    }

    // MARK: - Private

    private func buildRequest(text: String, sourceLang: String?, targetLang: String, model: String) throws -> URLRequest {
        let baseURL = Defaults[baseURLKey].trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(baseURL)/v1/messages") else {
            throw TranslationError.invalidURL
        }
        let apiKey = Defaults[apiKeyKey]
        guard !apiKey.isEmpty else {
            throw TranslationError.missingAPIKey
        }

        let messages = resolveChatMessages(
            systemPromptTemplate: Defaults[systemPromptKey],
            text: text,
            targetLang: targetLang
        )
        let effort = Defaults[reasoningEffortKey]
        let body = Self.requestBody(
            model: model,
            messages: messages,
            maxTokens: Defaults[maxTokensKey],
            effort: effort
        )

        var request = URLRequest(url: url)
        request.timeoutInterval = effort.timeout(default: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    static func requestBody(
        model: String,
        systemPrompt: String,
        text: String,
        maxTokens: Int,
        effort: ReasoningEffort
    ) -> [String: Any] {
        requestBody(
            model: model,
            messages: [
                AIChatMessage(role: .system, content: systemPrompt),
                AIChatMessage(role: .user, content: text),
            ],
            maxTokens: maxTokens,
            effort: effort
        )
    }

    static func requestBody(
        model: String,
        messages: [AIChatMessage],
        maxTokens: Int,
        effort: ReasoningEffort
    ) -> [String: Any] {
        let systemParts = messages
            .filter { $0.role == .system }
            .map { $0.content.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var mergedConversation: [AIChatMessage] = []
        for message in messages where message.role != .system {
            if let last = mergedConversation.last, last.role == message.role {
                let mergedContent: String
                if last.content.isEmpty {
                    mergedContent = message.content
                } else if message.content.isEmpty {
                    mergedContent = last.content
                } else {
                    mergedContent = "\(last.content)\n\n\(message.content)"
                }
                mergedConversation[mergedConversation.count - 1] = AIChatMessage(
                    role: last.role,
                    content: mergedContent
                )
            } else {
                mergedConversation.append(message)
            }
        }
        let conversationMessages = mergedConversation.map(\.dictionaryValue)

        var body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "stream": true,
            "messages": conversationMessages,
        ]
        if !systemParts.isEmpty {
            body["system"] = systemParts.joined(separator: "\n\n")
        }
        if let budget = effort.anthropicBudget {
            let limit = outputTokenLimit(model: model)
            body["max_tokens"] = min(max(maxTokens, 1), limit - budget) + budget
            if supportsAdaptiveThinking(model: model) {
                body["thinking"] = ["type": "adaptive", "display": "summarized"]
                body["output_config"] = ["effort": effort == .minimal ? ReasoningEffort.low.rawValue : effort.rawValue]
            } else {
                body["thinking"] = ["type": "enabled", "budget_tokens": budget]
            }
        }
        return body
    }

    private static func outputTokenLimit(model: String) -> Int {
        if supportsAdaptiveThinking(model: model) { return 128_000 }
        let parts = model.lowercased().split(separator: "-")
        if parts.starts(with: ["claude", "opus", "4"]), parts.count == 3 || parts[3] != "5" {
            return 32_000
        }
        return 64_000
    }

    private static func supportsAdaptiveThinking(model: String) -> Bool {
        let parts = model.lowercased().split(separator: "-")
        guard parts.count >= 3, parts[0] == "claude" else { return false }
        if parts[1] == "mythos", parts[2] == "preview" { return true }
        guard let major = Int(parts[2]), ["opus", "sonnet", "haiku", "fable", "mythos"].contains(parts[1]) else {
            return false
        }
        if major >= 5 { return true }
        return major == 4 && ["opus", "sonnet"].contains(parts[1])
            && parts.count >= 4 && (6...99).contains(Int(parts[3]) ?? 0)
    }

    private func streamAnthropicSSE(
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
            // Try to extract a clear error message from the response
            if let data = errorBody.data(using: .utf8),
               let errorResponse = try? JSONDecoder().decode(AnthropicErrorResponse.self, from: data) {
                throw TranslationError.apiError(
                    statusCode: httpResponse.statusCode,
                    message: errorResponse.error.message
                )
            }
            throw TranslationError.apiError(statusCode: httpResponse.statusCode, message: errorBody)
        }

        for try await line in bytes.lines {
            guard !Task.isCancelled else { break }

            // Skip event: lines, empty lines, and non-data lines
            guard line.hasPrefix("data: ") else { continue }
            let payload = String(line.dropFirst(6))

            guard let data = payload.data(using: .utf8),
                  let event = try? JSONDecoder().decode(AnthropicSSEEvent.self, from: data)
            else { continue }

            switch event.type {
            case "content_block_delta":
                if let translationEvent = event.translationEvent {
                    continuation.yield(translationEvent)
                }
            case "message_stop":
                return
            case "message_delta":
                try event.validateStopReason()
            case "error":
                if let error = event.error {
                    throw TranslationError.apiError(statusCode: 0, message: error.message)
                }
            default:
                // message_start, content_block_start, content_block_stop, ping — skip
                continue
            }
        }
    }
}

// MARK: - Anthropic SSE Decodable Types

/// Unified Anthropic SSE event with optional fields for different event types.
struct AnthropicSSEEvent: Decodable {
    let type: String
    let delta: Delta?
    let error: ErrorDetail?

    struct Delta: Decodable {
        let type: String?
        let text: String?
        let thinking: String?
        let stopReason: String?

        private enum CodingKeys: String, CodingKey {
            case type, text, thinking
            case stopReason = "stop_reason"
        }
    }

    func validateStopReason() throws {
        if delta?.stopReason == "max_tokens" {
            throw TranslationError.outputTokenLimitReached
        }
    }

    var translationEvent: TranslationStreamEvent? {
        guard type == "content_block_delta", let delta else { return nil }
        switch delta.type {
        case "text_delta": return delta.text.flatMap { $0.isEmpty ? nil : .content($0) }
        case "thinking_delta": return delta.thinking.flatMap { $0.isEmpty ? nil : .reasoning($0) }
        default: return nil
        }
    }

    struct ErrorDetail: Decodable {
        let type: String
        let message: String
    }
}
