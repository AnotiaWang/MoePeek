import Foundation
import Testing
@testable import MoePeek

@Suite struct OpenAIEndpointTests {
    @Test(arguments: [
        (
            "https://api.openai.com/v1",
            "https://api.openai.com/v1/chat/completions",
            "https://api.openai.com/v1/models"
        ),
        (
            "https://open.bigmodel.cn/api/paas/v4",
            "https://open.bigmodel.cn/api/paas/v4/chat/completions",
            "https://open.bigmodel.cn/api/paas/v4/models"
        ),
        (
            "https://openrouter.ai/api/v1/",
            "https://openrouter.ai/api/v1/chat/completions",
            "https://openrouter.ai/api/v1/models"
        ),
        (
            "https://api.openai.com/v1/chat/completions",
            "https://api.openai.com/v1/chat/completions",
            "https://api.openai.com/v1/models"
        ),
        (
            "https://api.openai.com/v1/chat/completions/",
            "https://api.openai.com/v1/chat/completions",
            "https://api.openai.com/v1/models"
        ),
        (
            "https://gateway.internal/chat/completions",
            "https://gateway.internal/chat/completions",
            "https://gateway.internal/models"
        ),
        (
            "https://api.openai.com/v1/completions",
            "https://api.openai.com/v1/chat/completions",
            "https://api.openai.com/v1/models"
        ),
        (
            "https://api.openai.com",
            "https://api.openai.com/v1/chat/completions",
            "https://api.openai.com/v1/models"
        ),
        (
            "http://localhost:11434/",
            "http://localhost:11434/v1/chat/completions",
            "http://localhost:11434/v1/models"
        ),
        (
            "https://example.openai.azure.com/openai/deployments/gpt-4o/chat/completions?api-version=2024-06-01",
            "https://example.openai.azure.com/openai/deployments/gpt-4o/chat/completions?api-version=2024-06-01",
            "https://example.openai.azure.com/openai/deployments/gpt-4o/models?api-version=2024-06-01"
        ),
    ])
    func derivesChatAndModelsURLs(raw: String, expectedChat: String, expectedModels: String) throws {
        let endpoint = try #require(OpenAIEndpoint(rawURL: raw))
        #expect(endpoint.chatCompletionsURL.absoluteString == expectedChat)
        #expect(endpoint.modelsURL.absoluteString == expectedModels)
    }

    @Test(arguments: [
        "",
        "   ",
        "api.openai.com/v1",
        "ftp://api.openai.com/v1",
        "https://",
        "not a url",
    ])
    func rejectsInvalidURLs(raw: String) {
        #expect(OpenAIEndpoint(rawURL: raw) == nil)
    }

    @Test func applyAuthHeadersSetsDualHeadersOnlyWhenKeyNonEmpty() throws {
        let url = try #require(URL(string: "https://api.openai.com/v1/chat/completions"))

        var withKey = URLRequest(url: url)
        OpenAIEndpoint.applyAuthHeaders(
            apiKey: "sk-test-123",
            extraHeaders: ["X-Title": "MoePeek"],
            to: &withKey
        )
        #expect(withKey.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test-123")
        #expect(withKey.value(forHTTPHeaderField: "api-key") == "sk-test-123")
        #expect(withKey.value(forHTTPHeaderField: "X-Title") == "MoePeek")

        var withoutKey = URLRequest(url: url)
        OpenAIEndpoint.applyAuthHeaders(
            apiKey: "   ",
            extraHeaders: ["X-Title": "MoePeek"],
            to: &withoutKey
        )
        #expect(withoutKey.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(withoutKey.value(forHTTPHeaderField: "api-key") == nil)
        #expect(withoutKey.value(forHTTPHeaderField: "X-Title") == "MoePeek")
    }

    @Test(arguments: [
        ("http://localhost:1234", "http://localhost:1234/v1/models"),
        ("http://localhost:1234/", "http://localhost:1234/v1/models"),
        ("http://localhost:1234/v1", "http://localhost:1234/v1/models"),
        ("http://localhost:1234/v1/", "http://localhost:1234/v1/models"),
        ("http://localhost:1234/v1/chat/completions", "http://localhost:1234/v1/models"),
        ("http://localhost:1234/v1/chat/completions/", "http://localhost:1234/v1/models"),
        ("http://localhost:1234/chat/completions", "http://localhost:1234/models"),
        ("https://proxy.example.com/lm/v1/chat/completions?token=abc", "https://proxy.example.com/lm/v1/models?token=abc"),
    ])
    func lmStudioNormalizesModelsURL(raw: String, expected: String) throws {
        let url = try #require(LMStudioProvider.modelsURL(from: raw))
        #expect(url.absoluteString == expected)
    }

    @Test(arguments: [
        ("http://localhost:11434", "http://localhost:11434", "http://localhost:11434/api/tags"),
        ("http://localhost:11434/", "http://localhost:11434", "http://localhost:11434/api/tags"),
        ("http://localhost:11434/v1", "http://localhost:11434", "http://localhost:11434/api/tags"),
        ("http://localhost:11434/v1/", "http://localhost:11434", "http://localhost:11434/api/tags"),
        ("http://localhost:11434/v1/chat/completions", "http://localhost:11434", "http://localhost:11434/api/tags"),
        ("http://localhost:11434/v1/chat/completions/", "http://localhost:11434", "http://localhost:11434/api/tags"),
        ("http://localhost:11434/chat/completions", "http://localhost:11434", "http://localhost:11434/api/tags"),
        ("http://localhost:11434/chat/completions/", "http://localhost:11434", "http://localhost:11434/api/tags"),
        ("http://localhost:11434/api/tags", "http://localhost:11434", "http://localhost:11434/api/tags"),
        ("https://proxy.example.com/ollama/v1/chat/completions", "https://proxy.example.com/ollama", "https://proxy.example.com/ollama/api/tags"),
        ("https://proxy.example.com/ollama/v1", "https://proxy.example.com/ollama", "https://proxy.example.com/ollama/api/tags"),
        ("https://proxy.example.com/ollama/", "https://proxy.example.com/ollama", "https://proxy.example.com/ollama/api/tags"),
        ("https://proxy.example.com/myv1", "https://proxy.example.com/myv1", "https://proxy.example.com/myv1/api/tags"),
    ])
    func ollamaNormalizesRootAndAPITagsURLs(raw: String, expectedRoot: String, expectedTags: String) throws {
        let rootURL = try #require(OllamaProvider.normalizedRootURL(from: raw))
        let tagsURL = try #require(OllamaProvider.apiTagsURL(from: raw))
        #expect(rootURL.absoluteString == expectedRoot)
        #expect(tagsURL.absoluteString == expectedTags)
    }

    @Test(arguments: ["", "   ", "localhost:11434", "ftp://localhost:11434", "http://", "not a url"])
    func localLLMNormalizationRejectsInvalidURLs(raw: String) {
        #expect(LMStudioProvider.modelsURL(from: raw) == nil)
        #expect(OllamaProvider.normalizedRootURL(from: raw) == nil)
        #expect(OllamaProvider.apiTagsURL(from: raw) == nil)
    }
}
