import Foundation

/// Normalizes OpenAI-compatible endpoint URLs and applies standard authentication headers.
/// Accepts either a Base URL (e.g. `https://api.openai.com/v1`, `https://open.bigmodel.cn/api/paas/v4`)
/// or a full completions URL (e.g. `https://api.openai.com/v1/chat/completions`,
/// `https://example.openai.azure.com/openai/deployments/gpt-4o/chat/completions?api-version=2024-06-01`),
/// deriving both `chatCompletionsURL` and `modelsURL` while preserving query items.
struct OpenAIEndpoint: Sendable, Equatable {
    let chatCompletionsURL: URL
    let modelsURL: URL

    private static let chatCompletionsSuffix = "/chat/completions"
    private static let legacyCompletionsSuffix = "/completions"

    init?(rawURL: String) {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              var baseComponents = URLComponents(string: trimmed),
              let scheme = baseComponents.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = baseComponents.host,
              !host.isEmpty
        else {
            return nil
        }

        baseComponents.fragment = nil

        var normalizedPath = baseComponents.path
        while normalizedPath.hasSuffix("/") {
            normalizedPath.removeLast()
        }

        let lowerPath = normalizedPath.lowercased()
        let chatPath: String
        let modelsPath: String

        if lowerPath.hasSuffix(Self.chatCompletionsSuffix) {
            let prefix = String(normalizedPath.dropLast(Self.chatCompletionsSuffix.count))
            chatPath = prefix + Self.chatCompletionsSuffix
            modelsPath = prefix + "/models"
        } else if lowerPath.hasSuffix(Self.legacyCompletionsSuffix) {
            let prefix = String(normalizedPath.dropLast(Self.legacyCompletionsSuffix.count))
            chatPath = prefix + Self.chatCompletionsSuffix
            modelsPath = prefix + "/models"
        } else if normalizedPath.isEmpty {
            chatPath = "/v1" + Self.chatCompletionsSuffix
            modelsPath = "/v1/models"
        } else {
            chatPath = normalizedPath + Self.chatCompletionsSuffix
            modelsPath = normalizedPath + "/models"
        }

        var chatComponents = baseComponents
        chatComponents.path = chatPath

        var modelsComponents = baseComponents
        modelsComponents.path = modelsPath

        guard let chatURL = chatComponents.url,
              let modelsURL = modelsComponents.url
        else {
            return nil
        }

        self.chatCompletionsURL = chatURL
        self.modelsURL = modelsURL
    }

    /// Applies dual authentication headers (`Authorization: Bearer <key>` and `api-key: <key>`)
    /// when `apiKey` is non-empty, followed by any provider-specific `extraHeaders`.
    static func applyAuthHeaders(
        apiKey: String,
        extraHeaders: [String: String]? = nil,
        to request: inout URLRequest
    ) {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
            request.setValue(trimmedKey, forHTTPHeaderField: "api-key")
        }
        for (name, value) in extraHeaders ?? [:] {
            request.setValue(value, forHTTPHeaderField: name)
        }
    }
}
