import Defaults
import Foundation
import SwiftUI

/// A parameterized provider for any OpenAI-compatible API (OpenAI, DeepSeek, etc.).
struct OpenAICompatibleProvider: ReasoningTranslationProvider {
    let id: String
    let displayName: String
    let iconSystemName: String
    let iconAssetName: String?
    let isCustom: Bool
    let supportsStreaming = true
    let isAvailable = true

    /// Extra HTTP headers to add to all requests (e.g. OpenRouter's X-Title for app attribution).
    let extraHeaders: [String: String]?
    let session: URLSession

    var category: ProviderCategory { isCustom ? .custom : .llm }
    var isDeletable: Bool { isCustom }

    // Namespaced Defaults keys
    let baseURLKey: Defaults.Key<String>
    let modelKey: Defaults.Key<String>
    let enabledModelsKey: Defaults.Key<Set<String>>
    let systemPromptKey: Defaults.Key<String>
    let apiKeyKey: Defaults.Key<String>
    let guideURL: String?

    /// All UserDefaults suffixes used by this provider type.
    private static let defaultsSuffixes = ["baseURL", "apiKey", "model", "enabledModels", "systemPrompt", "reasoningEffort"]

    /// Remove all UserDefaults keys associated with the given provider id.
    /// Uses `UserDefaults.standard` directly because the Defaults library
    /// does not expose an API for removing keys by name.
    static func cleanupDefaults(for id: String) {
        for suffix in defaultsSuffixes {
            UserDefaults.standard.removeObject(forKey: "provider_\(id)_\(suffix)")
        }
    }

    init(
        id: String,
        displayName: String,
        iconSystemName: String = "globe",
        iconAssetName: String? = nil,
        defaultBaseURL: String,
        defaultModel: String,
        guideURL: String? = nil,
        isCustom: Bool = false,
        extraHeaders: [String: String]? = nil,
        session: URLSession = translationURLSession
    ) {
        self.id = id
        self.displayName = displayName
        self.iconSystemName = iconSystemName
        self.iconAssetName = iconAssetName
        self.isCustom = isCustom
        self.extraHeaders = extraHeaders
        self.session = session
        self.baseURLKey = .init("provider_\(id)_baseURL", default: defaultBaseURL)
        self.modelKey = .init("provider_\(id)_model", default: defaultModel)
        self.enabledModelsKey = .init("provider_\(id)_enabledModels", default: [])
        self.systemPromptKey = .init(
            "provider_\(id)_systemPrompt",
            default: "Translate the following text to {targetLang}. Only output the translation, nothing else."
        )
        self.apiKeyKey = .init("provider_\(id)_apiKey", default: "")
        self.guideURL = guideURL
    }

    init(definition: CustomProviderDefinition) {
        self.init(
            id: definition.id,
            displayName: definition.name,
            iconSystemName: "server.rack",
            iconAssetName: nil,
            defaultBaseURL: definition.defaultBaseURL,
            defaultModel: definition.defaultModel,
            isCustom: true,
            extraHeaders: nil
        )
    }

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
                    let (bytes, response) = try await session.bytes(for: request)
                    try await streamOpenAISSE(bytes, response: response, to: continuation)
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
        AnyView(OpenAICompatibleSettingsView(provider: self))
    }

    // MARK: - Request Construction

    func buildRequest(text: String, sourceLang: String?, targetLang: String, model: String) throws -> URLRequest {
        guard let endpoint = OpenAIEndpoint(rawURL: Defaults[baseURLKey]) else {
            throw TranslationError.invalidURL
        }
        let apiKey = Defaults[apiKeyKey]
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TranslationError.missingAPIKey
        }

        let messages = resolveChatMessages(
            systemPromptTemplate: Defaults[systemPromptKey],
            text: text,
            targetLang: targetLang
        )

        let effort = Defaults[reasoningEffortKey]
        let body = openAIChatBody(model: model, messages: messages, effort: effort)

        var request = URLRequest(url: endpoint.chatCompletionsURL)
        request.timeoutInterval = effort.timeout(default: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        OpenAIEndpoint.applyAuthHeaders(apiKey: apiKey, extraHeaders: extraHeaders, to: &request)
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }
}
