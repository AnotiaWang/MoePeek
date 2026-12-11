import Defaults
import Foundation
import Synchronization
import Testing
@testable import MoePeek

@MainActor
@Suite(.serialized)
struct OpenAITransportTests {
    @Test func sendsFullChatURLDualAuthHeadersAndMultiTurnMessages() async throws {
        let providerID = "test_m4_multiturn_\(UUID().uuidString)"
        defer { OpenAICompatibleProvider.cleanupDefaults(for: providerID) }

        let session = makeSession { request in
            #expect(request.url?.absoluteString == "https://proxy.example.test/v1/chat/completions")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-dual-key")
            #expect(request.value(forHTTPHeaderField: "api-key") == "sk-dual-key")
            #expect(request.value(forHTTPHeaderField: "X-Custom") == "MoePeek")

            let body = try decodeJSONBody(from: request)
            let messages = try #require(body["messages"] as? [[String: String]])
            #expect(messages.count == 4)
            #expect(messages[0] == ["role": "system", "content": "sys prompt"])
            #expect(messages[1] == ["role": "user", "content": "example in"])
            #expect(messages[2] == ["role": "assistant", "content": "example out"])
            #expect(messages[3] == ["role": "user", "content": "real query"])

            let sse = """
            data: {"choices":[{"delta":{"reasoning_content":"think"}}]}

            data:{"choices":[{"delta":{"content":"Hello "}}]}

            data: {"choices":[{"delta":{"content":"world"}}]}

            data: [DONE]

            """
            return MockHTTPResponse(
                statusCode: 200,
                headers: ["Content-Type": "text/event-stream; charset=utf-8"],
                body: Data(sse.utf8)
            )
        }
        defer { session.invalidateAndCancel() }

        let provider = OpenAICompatibleProvider(
            id: providerID,
            displayName: "Test",
            defaultBaseURL: "https://proxy.example.test/v1/chat/completions",
            defaultModel: "gpt-4o-mini",
            extraHeaders: ["X-Custom": "MoePeek"],
            session: session
        )
        Defaults[provider.apiKeyKey] = "sk-dual-key"

        let multiTurn: [AIChatMessage] = [
            AIChatMessage(role: .system, content: "sys prompt"),
            AIChatMessage(role: .user, content: "example in"),
            AIChatMessage(role: .assistant, content: "example out"),
            AIChatMessage(role: .user, content: "real query"),
        ]

        let events = try await TranslationRequestContext.$chatMessages.withValue(multiTurn) {
            try await collectEvents(from: provider.translateStream("real query", from: "en", to: "zh-Hans"))
        }

        #expect(events == [.reasoning("think"), .content("Hello "), .content("world")])
    }

    @Test func fallsBackToNonStreamingJSONResponseAutomatically() async throws {
        let providerID = "test_m4_json_fallback_\(UUID().uuidString)"
        defer { OpenAICompatibleProvider.cleanupDefaults(for: providerID) }

        let session = makeSession { _ in
            let payload = #"{"choices":[{"message":{"reasoning_content":"step","content":"你好世界"},"finish_reason":"stop"}]}"#
            return MockHTTPResponse(
                statusCode: 200,
                headers: ["Content-Type": "application/json; charset=utf-8"],
                body: Data(payload.utf8)
            )
        }
        defer { session.invalidateAndCancel() }

        let provider = OpenAICompatibleProvider(
            id: providerID,
            displayName: "Test",
            defaultBaseURL: "https://api.example.test/v1",
            defaultModel: "gpt-4o-mini",
            session: session
        )
        Defaults[provider.apiKeyKey] = "sk-test"

        let events = try await collectEvents(from: provider.translateStream("Hello world", from: "en", to: "zh-Hans"))
        #expect(events == [.reasoning("step"), .content("你好世界")])
    }

    @Test func nonStreamingJSONFallbackYieldsContentBeforeOutputLimitError() async throws {
        let providerID = "test_m4_json_limit_\(UUID().uuidString)"
        defer { OpenAICompatibleProvider.cleanupDefaults(for: providerID) }

        let session = makeSession { _ in
            let payload = #"{"choices":[{"message":{"content":"Partial output"},"finish_reason":"length"}]}"#
            return MockHTTPResponse(
                statusCode: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(payload.utf8)
            )
        }
        defer { session.invalidateAndCancel() }

        let provider = OpenAICompatibleProvider(
            id: providerID,
            displayName: "Test",
            defaultBaseURL: "https://api.example.test/v1",
            defaultModel: "gpt-4o-mini",
            session: session
        )
        Defaults[provider.apiKeyKey] = "sk-test"

        var received: [TranslationStreamEvent] = []
        var caughtError: (any Error)?
        do {
            for try await event in provider.translateStream("Hello", from: "en", to: "zh-Hans") {
                received.append(event)
            }
        } catch {
            caughtError = error
        }

        #expect(received == [.content("Partial output")])
        guard case .outputTokenLimitReached? = caughtError as? TranslationError else {
            Issue.record("Expected outputTokenLimitReached, got \(String(describing: caughtError))")
            return
        }
    }

    @Test func nonStreamingJSONHTTP200InlineErrorThrowsAPIError() async throws {
        let providerID = "test_m4_json_inline_error_\(UUID().uuidString)"
        defer { OpenAICompatibleProvider.cleanupDefaults(for: providerID) }

        let session = makeSession { _ in
            let payload = #"{"error":{"message":"Quota exceeded"}}"#
            return MockHTTPResponse(
                statusCode: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(payload.utf8)
            )
        }
        defer { session.invalidateAndCancel() }

        let provider = OpenAICompatibleProvider(
            id: providerID,
            displayName: "Test",
            defaultBaseURL: "https://api.example.test/v1",
            defaultModel: "gpt-4o-mini",
            session: session
        )
        Defaults[provider.apiKeyKey] = "sk-test"

        let error = await #expect(throws: TranslationError.self) {
            _ = try await collectEvents(from: provider.translateStream("Hello", from: "en", to: "zh-Hans"))
        }
        guard case .apiError(statusCode: 200, message: "Quota exceeded")? = error else {
            Issue.record("Unexpected error: \(String(describing: error))")
            return
        }
    }

    @Test func unexpectedHTMLContentTypeThrowsTransportError() async throws {
        let providerID = "test_m4_html_ct_\(UUID().uuidString)"
        defer { OpenAICompatibleProvider.cleanupDefaults(for: providerID) }

        let session = makeSession { _ in
            MockHTTPResponse(
                statusCode: 200,
                headers: ["Content-Type": "text/html; charset=utf-8"],
                body: Data("<html><body>Gateway Page</body></html>".utf8)
            )
        }
        defer { session.invalidateAndCancel() }

        let provider = OpenAICompatibleProvider(
            id: providerID,
            displayName: "Test",
            defaultBaseURL: "https://api.example.test/v1",
            defaultModel: "gpt-4o-mini",
            session: session
        )
        Defaults[provider.apiKeyKey] = "sk-test"

        let error = await #expect(throws: StreamTransportError.self) {
            _ = try await collectEvents(from: provider.translateStream("Hello", from: "en", to: "zh-Hans"))
        }
        guard case .unexpectedContentType? = error else {
            Issue.record("Expected unexpectedContentType, got \(String(describing: error))")
            return
        }
    }

    @Test func malformedTrailingSSEFrameAlwaysThrowsFromTransportAndPipelineOwnsTolerance() async throws {
        let providerID = "test_m4_trailing_\(UUID().uuidString)"
        defer { OpenAICompatibleProvider.cleanupDefaults(for: providerID) }

        let longSession = makeSession { _ in
            let sse = """
            data: {"choices":[{"delta":{"content":"Hello, world!"}}]}

            data: {malformed-tail-frame

            """
            return MockHTTPResponse(
                statusCode: 200,
                headers: ["Content-Type": "text/event-stream"],
                body: Data(sse.utf8)
            )
        }
        defer { longSession.invalidateAndCancel() }

        let provider = OpenAICompatibleProvider(
            id: providerID,
            displayName: "Test",
            defaultBaseURL: "https://api.example.test/v1",
            defaultModel: "gpt-4o-mini",
            session: longSession
        )
        Defaults[provider.apiKeyKey] = "sk-test"

        var longUpdates: [StreamTextPipeline.Update] = []
        let longPipeline = StreamTextPipeline(sourceText: "你好世界") { longUpdates.append($0) }
        var longCaughtError: (any Error)?
        do {
            for try await event in provider.translateStream("你好世界", from: "zh-Hans", to: "en") {
                longPipeline.append(event)
            }
            longPipeline.finish()
        } catch {
            longCaughtError = error
            longPipeline.fail(error)
        }

        guard case .malformedSSEFrame? = longCaughtError as? StreamTransportError else {
            Issue.record("Expected transport to throw malformedSSEFrame, got \(String(describing: longCaughtError))")
            return
        }
        if case let .completed(text)? = longUpdates.last {
            #expect(text == "Hello, world!")
        } else {
            Issue.record("Expected StreamTextPipeline to tolerate malformed trailing frame once >= 8 chars accumulated")
        }

        let shortSession = makeSession { _ in
            let sse = """
            data: {"choices":[{"delta":{"content":"Short"}}]}

            data: {malformed-tail-frame

            """
            return MockHTTPResponse(
                statusCode: 200,
                headers: ["Content-Type": "text/event-stream"],
                body: Data(sse.utf8)
            )
        }
        defer { shortSession.invalidateAndCancel() }

        let shortProvider = OpenAICompatibleProvider(
            id: providerID,
            displayName: "Test",
            defaultBaseURL: "https://api.example.test/v1",
            defaultModel: "gpt-4o-mini",
            session: shortSession
        )

        var shortUpdates: [StreamTextPipeline.Update] = []
        let shortPipeline = StreamTextPipeline(sourceText: "短") { shortUpdates.append($0) }
        var shortCaughtError: (any Error)?
        do {
            for try await event in shortProvider.translateStream("短", from: "zh-Hans", to: "en") {
                shortPipeline.append(event)
            }
            shortPipeline.finish()
        } catch {
            shortCaughtError = error
            shortPipeline.fail(error)
        }

        guard case .malformedSSEFrame? = shortCaughtError as? StreamTransportError else {
            Issue.record("Expected malformedSSEFrame, got \(String(describing: shortCaughtError))")
            return
        }
        if case let .failed(pipelineError)? = shortUpdates.last,
           case StreamTransportError.malformedSSEFrame = pipelineError {
            // Expected
        } else {
            Issue.record("Expected StreamTextPipeline to fail when < 8 chars accumulated before malformed frame")
        }
    }

    @Test func sseFinalFrameYieldsDeltaContentBeforeOutputLimitError() async throws {
        let payload = #"{"choices":[{"delta":{"reasoning_content":"final step","content":"Final chunk"},"finish_reason":"length"}]}"#
        let parsed = try OpenAISSEChunk.parsedEvents(in: payload)
        #expect(parsed.events == [.reasoning("final step"), .content("Final chunk")])
        #expect(parsed.hitOutputLimit)

        let providerID = "test_m4_sse_limit_delta_\(UUID().uuidString)"
        defer { OpenAICompatibleProvider.cleanupDefaults(for: providerID) }

        let session = makeSession { _ in
            let sse = """
            data: {"choices":[{"delta":{"content":"Hello "}}]}

            data: {"choices":[{"delta":{"content":"world"},"finish_reason":"length"}]}

            """
            return MockHTTPResponse(
                statusCode: 200,
                headers: ["Content-Type": "text/event-stream"],
                body: Data(sse.utf8)
            )
        }
        defer { session.invalidateAndCancel() }

        let provider = OpenAICompatibleProvider(
            id: providerID,
            displayName: "Test",
            defaultBaseURL: "https://api.example.test/v1",
            defaultModel: "gpt-4o-mini",
            session: session
        )
        Defaults[provider.apiKeyKey] = "sk-test"

        var received: [TranslationStreamEvent] = []
        var caughtError: (any Error)?
        do {
            for try await event in provider.translateStream("你好", from: "zh-Hans", to: "en") {
                received.append(event)
            }
        } catch {
            caughtError = error
        }

        #expect(received == [.content("Hello "), .content("world")])
        guard case .outputTokenLimitReached? = caughtError as? TranslationError else {
            Issue.record("Expected outputTokenLimitReached, got \(String(describing: caughtError))")
            return
        }
    }

    @Test(arguments: [
        ("application/json", #"{"choices":[{"message":{"content":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}]}"#),
        ("text/plain", #"{"choices":[{"message":{"content":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}]}"#),
        ("text/plain", "{\n  \"choices\": [{\"message\": {\"content\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"}}]\n}"),
    ])
    func oversizedJSONPayloadThrowsInvalidJSONPayloadImmediately(contentType: String, oversizedBody: String) async throws {
        let providerID = "test_m4_json_limit_bytes_\(UUID().uuidString)"
        defer { OpenAICompatibleProvider.cleanupDefaults(for: providerID) }

        let session = makeSession { _ in
            MockHTTPResponse(
                statusCode: 200,
                headers: ["Content-Type": contentType],
                body: Data(oversizedBody.utf8)
            )
        }
        defer { session.invalidateAndCancel() }

        let provider = OpenAICompatibleProvider(
            id: providerID,
            displayName: "Test",
            defaultBaseURL: "https://api.example.test/v1",
            defaultModel: "gpt-4o-mini",
            session: session
        )
        let url = try #require(URL(string: "https://api.example.test/v1/chat/completions"))
        let request = URLRequest(url: url)

        let error = await #expect(throws: StreamTransportError.self) {
            _ = try await Self.collectStream(
                provider: provider,
                session: session,
                request: request,
                maxFallbackJSONBytes: 32
            )
        }
        guard case .invalidJSONPayload? = error else {
            Issue.record("Expected invalidJSONPayload for \(contentType), got \(String(describing: error))")
            return
        }
    }

    @Test func anthropicRequestBodyExtractsSystemAndPreservesMultiTurnMessages() throws {
        let messages: [AIChatMessage] = [
            AIChatMessage(role: .system, content: "You are a dictionary assistant."),
            AIChatMessage(role: .user, content: "album"),
            AIChatMessage(role: .assistant, content: "发音：/ ˈælbəm /"),
            AIChatMessage(role: .user, content: "raven"),
        ]
        let body = AnthropicProvider.requestBody(
            model: "claude-sonnet-4-5-20250929",
            messages: messages,
            maxTokens: 4096,
            effort: .default
        )

        #expect(body["system"] as? String == "You are a dictionary assistant.")
        let serializedMessages = try #require(body["messages"] as? [[String: String]])
        #expect(serializedMessages == [
            ["role": "user", "content": "album"],
            ["role": "assistant", "content": "发音：/ ˈælbəm /"],
            ["role": "user", "content": "raven"],
        ])
    }

    @Test func anthropicRequestBodyFiltersWhitespaceSystemAndMergesAdjacentSameRoleMessages() throws {
        let whitespaceOnlySystemBody = AnthropicProvider.requestBody(
            model: "claude-sonnet-4-5-20250929",
            messages: [
                AIChatMessage(role: .system, content: "   \n\t  "),
                AIChatMessage(role: .user, content: "Hello"),
            ],
            maxTokens: 1024,
            effort: .default
        )
        #expect(whitespaceOnlySystemBody["system"] == nil)

        let messages: [AIChatMessage] = [
            AIChatMessage(role: .system, content: "  First rule.  "),
            AIChatMessage(role: .system, content: " \n "),
            AIChatMessage(role: .user, content: "Part 1"),
            AIChatMessage(role: .system, content: "Second rule."),
            AIChatMessage(role: .user, content: "Part 2"),
            AIChatMessage(role: .assistant, content: "Reply A"),
            AIChatMessage(role: .assistant, content: "Reply B"),
            AIChatMessage(role: .user, content: "Follow-up"),
        ]
        let body = AnthropicProvider.requestBody(
            model: "claude-sonnet-4-5-20250929",
            messages: messages,
            maxTokens: 1024,
            effort: .default
        )

        #expect(body["system"] as? String == "First rule.\n\nSecond rule.")
        let serializedMessages = try #require(body["messages"] as? [[String: String]])
        #expect(serializedMessages == [
            ["role": "user", "content": "Part 1\n\nPart 2"],
            ["role": "assistant", "content": "Reply A\n\nReply B"],
            ["role": "user", "content": "Follow-up"],
        ])
    }

    @Test func resolveChatMessagesAppendsMarkdownAddendumOnce() {
        let provider = OpenAICompatibleProvider(
            id: "test_m4_markdown_ctx",
            displayName: "Test",
            defaultBaseURL: "https://api.example.test/v1",
            defaultModel: "gpt-4o-mini"
        )
        let baseMessages = [
            AIChatMessage(role: .system, content: "Translate cleanly."),
            AIChatMessage(role: .user, content: "**Bold**"),
        ]

        let resolved = TranslationRequestContext.$sourceIsMarkdown.withValue(true) {
            TranslationRequestContext.$chatMessages.withValue(baseMessages) {
                provider.resolveChatMessages(systemPromptTemplate: "unused", text: "**Bold**", targetLang: "zh-Hans")
            }
        }
        #expect(resolved.count == 2)
        #expect(resolved[0].content.contains(TranslationRequestContext.markdownPromptAddendum))

        // Already containing addendum should not duplicate it.
        let deduplicated = TranslationRequestContext.$sourceIsMarkdown.withValue(true) {
            TranslationRequestContext.$chatMessages.withValue(resolved) {
                provider.resolveChatMessages(systemPromptTemplate: "unused", text: "**Bold**", targetLang: "zh-Hans")
            }
        }
        #expect(deduplicated[0].content == resolved[0].content)
    }

    // MARK: - Helpers

    private func collectEvents(
        from stream: AsyncThrowingStream<TranslationStreamEvent, Error>
    ) async throws -> [TranslationStreamEvent] {
        var events: [TranslationStreamEvent] = []
        for try await event in stream {
            events.append(event)
        }
        return events
    }

    private nonisolated static func collectStream(
        provider: OpenAICompatibleProvider,
        session: URLSession,
        request: URLRequest,
        maxFallbackJSONBytes: Int
    ) async throws -> [TranslationStreamEvent] {
        let stream = AsyncThrowingStream<TranslationStreamEvent, Error> { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await session.bytes(for: request)
                    try await provider.streamOpenAISSE(
                        bytes,
                        response: response,
                        to: continuation,
                        maxFallbackJSONBytes: maxFallbackJSONBytes
                    )
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        var events: [TranslationStreamEvent] = []
        for try await event in stream {
            events.append(event)
        }
        return events
    }

    private func makeSession(
        handler: @escaping @Sendable (URLRequest) throws -> MockHTTPResponse
    ) -> URLSession {
        MockOpenAIURLProtocol.setHandler(handler)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockOpenAIURLProtocol.self]
        return URLSession(configuration: config)
    }
}

private struct MockHTTPResponse: Sendable {
    let statusCode: Int
    let headers: [String: String]
    let body: Data
}

private func decodeJSONBody(from request: URLRequest) throws -> [String: Any] {
    let bodyData: Data
    if let data = request.httpBody {
        bodyData = data
    } else {
        let stream = try #require(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        bodyData = data
    }
    return try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
}

private final class MockOpenAIURLProtocol: URLProtocol, @unchecked Sendable {
    private static let handlerStore = Mutex<(@Sendable (URLRequest) throws -> MockHTTPResponse)?>(nil)

    static func setHandler(_ handler: @escaping @Sendable (URLRequest) throws -> MockHTTPResponse) {
        handlerStore.withLock { $0 = handler }
    }

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            guard let handler = Self.handlerStore.withLock({ $0 }),
                  let url = request.url
            else {
                throw URLError(.badURL)
            }
            let mock = try handler(request)
            let response = try #require(HTTPURLResponse(
                url: url,
                statusCode: mock.statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: mock.headers
            ))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: mock.body)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
