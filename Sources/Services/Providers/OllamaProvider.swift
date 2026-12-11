import Defaults
import Foundation
import SwiftUI

/// Ollama local LLM provider. Uses Ollama's native API for model listing
/// and OpenAI-compatible endpoint for translation.
struct OllamaProvider: ReasoningTranslationProvider {
    let id = "ollama"
    let displayName = "Ollama"
    let iconAssetName: String? = "Ollama"
    let iconSystemName = "desktopcomputer"
    let category: ProviderCategory = .llm
    let supportsStreaming = true
    let isAvailable = true

    let baseURLKey = Defaults.Key<String>("provider_ollama_baseURL", default: "http://localhost:11434")
    let modelKey = Defaults.Key<String>("provider_ollama_model", default: "")
    let enabledModelsKey = Defaults.Key<Set<String>>("provider_ollama_enabledModels", default: [])
    let systemPromptKey = Defaults.Key<String>(
        "provider_ollama_systemPrompt",
        default: "Translate the following text to {targetLang}. Only output the translation, nothing else."
    )

    var resolvedBaseURL: String {
        Defaults[baseURLKey].trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    @MainActor
    var isConfigured: Bool { !Defaults[modelKey].isEmpty }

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
                let baseURL = resolvedBaseURL
                do {
                    guard !model.isEmpty else {
                        throw TranslationError.apiError(
                            statusCode: 0,
                            message: String(localized: "No model selected. Please select a model in Settings.")
                        )
                    }

                    guard let endpoint = OpenAIEndpoint(rawURL: baseURL) else {
                        throw TranslationError.invalidURL
                    }

                    let messages = resolveChatMessages(
                        systemPromptTemplate: Defaults[systemPromptKey],
                        text: text,
                        targetLang: targetLang
                    )

                    let effort = Defaults[reasoningEffortKey]
                    let body = openAIChatBody(model: model, messages: messages, effort: effort)

                    var request = URLRequest(url: endpoint.chatCompletionsURL)
                    request.timeoutInterval = effort.timeout(default: 60)
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.httpBody = try JSONSerialization.data(withJSONObject: body)

                    let (bytes, response) = try await translationURLSession.bytes(for: request)
                    try await streamOpenAISSE(bytes, response: response, to: continuation)
                    continuation.finish()
                } catch let error as URLError where error.code == .cannotConnectToHost || error.code == .timedOut {
                    continuation.finish(throwing: TranslationError.apiError(
                        statusCode: 0,
                        message: String(localized: "Ollama server not running at \(baseURL)")
                    ))
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    @MainActor
    func makeSettingsView() -> AnyView {
        AnyView(LocalLLMSettingsView(
            config: LocalLLMSettingsConfig(
                baseURLPlaceholder: "http://localhost:11434",
                serverCheckURL: { Self.apiTagsURL(from: $0) },
                providerName: "Ollama",
                downloadURL: "https://ollama.com",
                downloadLabel: "Download Ollama"
            ),
            baseURLKey: baseURLKey,
            modelKey: modelKey,
            enabledModelsKey: enabledModelsKey,
            systemPromptKey: systemPromptKey,
            reasoningEffortKey: reasoningEffortKey,
            fetchModels: fetchModels
        ))
    }

    /// Strips OpenAI-compatible path suffixes (`/v1/chat/completions`, `/chat/completions`, `/v1`)
    /// so Ollama's native endpoints (such as `/api/tags`) resolve against the server root.
    static func normalizedRootURL(from rawURL: String) -> URL? {
        normalizedRootComponents(from: rawURL)?.url
    }

    /// Resolves Ollama's native `/api/tags` endpoint from a base URL or OpenAI-compatible URL.
    static func apiTagsURL(from rawURL: String) -> URL? {
        guard var components = normalizedRootComponents(from: rawURL) else {
            return nil
        }
        components.path += "/api/tags"
        return components.url
    }

    private static func normalizedRootComponents(from rawURL: String) -> URLComponents? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty
        else {
            return nil
        }

        components.fragment = nil

        var normalizedPath = components.path
        while normalizedPath.hasSuffix("/") {
            normalizedPath.removeLast()
        }

        let suffixes = ["/v1/chat/completions", "/chat/completions", "/v1", "/api/tags"]
        let lowerPath = normalizedPath.lowercased()
        for suffix in suffixes where lowerPath.hasSuffix(suffix) {
            normalizedPath = String(normalizedPath.dropLast(suffix.count))
            while normalizedPath.hasSuffix("/") {
                normalizedPath.removeLast()
            }
            break
        }

        components.path = normalizedPath
        return components
    }

    /// Fetch available models from Ollama's native API.
    func fetchModels() async throws -> [String] {
        guard let url = Self.apiTagsURL(from: resolvedBaseURL) else {
            throw TranslationError.invalidURL
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 5

        let (data, response) = try await translationURLSession.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw TranslationError.invalidResponse
        }
        guard httpResponse.statusCode == 200 else {
            throw TranslationError.apiError(
                statusCode: httpResponse.statusCode,
                message: String(data: data, encoding: .utf8) ?? ""
            )
        }

        let decoded = try JSONDecoder().decode(OllamaTagsResponse.self, from: data)
        return decoded.models.map(\.name)
    }
}

// MARK: - Response Models

private struct OllamaTagsResponse: Decodable {
    let models: [Model]

    struct Model: Decodable {
        let name: String
    }
}
