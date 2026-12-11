import Foundation
import Synchronization
import Testing
@testable import MoePeek

@MainActor
@Suite struct StreamTextPipelineTests {
    @Test func leadingEdgeAndThrottledTrailingFlushCoalesceDeltas() async {
        let clock = ManualClock()
        let gate = ManualSleepGate()
        var updates: [StreamTextPipeline.Update] = []

        let pipeline = StreamTextPipeline(
            configuration: .init(sourceText: "你好", throttleInterval: .milliseconds(200)),
            clock: { clock.now() },
            sleep: { try await gate.sleep($0) },
            onUpdate: { updates.append($0) }
        )

        pipeline.append(.content("He"))
        #expect(updates.count == 1)
        if case let .streaming(first) = updates[0] {
            #expect(first == .init(content: "He", reasoning: "", contentStarted: true))
        } else {
            Issue.record("Expected initial leading-edge streaming snapshot")
        }

        clock.advance(by: .milliseconds(50))
        pipeline.append(.content("llo"))
        clock.advance(by: .milliseconds(50))
        pipeline.append(.content(" world"))
        #expect(updates.count == 1)

        await gate.waitUntilSleepScheduled(count: 1)
        #expect(gate.requestedDurations == [.milliseconds(150)])

        clock.advance(by: .milliseconds(150))
        gate.releaseAll()
        await settleMainActor()

        #expect(updates.count == 2)
        if case let .streaming(second) = updates[1] {
            #expect(second == .init(content: "Hello world", reasoning: "", contentStarted: true))
        } else {
            Issue.record("Expected trailing throttled streaming snapshot")
        }
    }

    @Test func firstContentAfterReasoningFlushesImmediately() {
        let clock = ManualClock()
        let gate = ManualSleepGate()
        var updates: [StreamTextPipeline.Update] = []

        let pipeline = StreamTextPipeline(
            configuration: .init(sourceText: "你好", throttleInterval: .milliseconds(200)),
            clock: { clock.now() },
            sleep: { try await gate.sleep($0) },
            onUpdate: { updates.append($0) }
        )

        pipeline.append(.reasoning("Step 1"))
        clock.advance(by: .milliseconds(30))
        pipeline.append(.reasoning(" Step 2"))
        #expect(updates.count == 1)

        clock.advance(by: .milliseconds(10))
        pipeline.append(.content("Hello"))
        #expect(updates.count == 2)

        if case let .streaming(snapshot) = updates[1] {
            #expect(snapshot == .init(content: "Hello", reasoning: "Step 1 Step 2", contentStarted: true))
        } else {
            Issue.record("Expected immediate flush on first content token after reasoning")
        }
    }

    @Test func terminalAtomicLockDiscardsStaleThrottledSnapshot() async {
        let clock = ManualClock()
        let gate = ManualSleepGate()
        var updates: [StreamTextPipeline.Update] = []

        let pipeline = StreamTextPipeline(
            configuration: .init(sourceText: "你好", throttleInterval: .milliseconds(200)),
            clock: { clock.now() },
            sleep: { try await gate.sleep($0) },
            onUpdate: { updates.append($0) }
        )

        pipeline.append(.content("Hi"))
        clock.advance(by: .milliseconds(20))
        pipeline.append(.content(" there"))
        await gate.waitUntilSleepScheduled(count: 1)

        pipeline.append(.content("!"))
        pipeline.finish()
        #expect(pipeline.isTerminated)

        // Release the previously scheduled throttle timer after finish() locked terminal state.
        clock.advance(by: .milliseconds(200))
        gate.releaseAll()
        pipeline.append(.content(" late-ignored"))
        await settleMainActor()

        #expect(updates.count == 2)
        if case let .completed(finalText) = updates[1] {
            #expect(finalText == "Hi there!")
        } else {
            Issue.record("Expected terminal .completed update without stale overwrite")
        }
    }

    @Test func sanitizeFinalTextHandlesStopTokensAndPairedQuotes() {
        #expect(StreamTextPipeline.sanitizeFinalText("Hello</s>", sourceText: "你好") == "Hello")
        #expect(StreamTextPipeline.sanitizeFinalText("Hello</s></s>\n", sourceText: "你好") == "Hello")
        #expect(StreamTextPipeline.sanitizeFinalText("Raw </s>", sourceText: "原文 </s>") == "Raw </s>")
        #expect(StreamTextPipeline.sanitizeFinalText("</s>", sourceText: "你好") == "")

        #expect(StreamTextPipeline.sanitizeFinalText("\"Hello world\"", sourceText: "你好世界") == "Hello world")
        #expect(StreamTextPipeline.sanitizeFinalText("「你好世界」", sourceText: "Hello world") == "你好世界")
        #expect(StreamTextPipeline.sanitizeFinalText("『你好世界』", sourceText: "Hello world") == "你好世界")
        #expect(StreamTextPipeline.sanitizeFinalText("“Hello world”", sourceText: "你好世界") == "Hello world")
        #expect(StreamTextPipeline.sanitizeFinalText("‘Hello world’", sourceText: "你好世界") == "Hello world")
        #expect(StreamTextPipeline.sanitizeFinalText("«Bonjour»", sourceText: "你好") == "Bonjour")
        #expect(StreamTextPipeline.sanitizeFinalText("‹Bonjour›", sourceText: "你好") == "Bonjour")
        #expect(StreamTextPipeline.sanitizeFinalText("﹁你好﹂", sourceText: "Hello") == "你好")
        #expect(StreamTextPipeline.sanitizeFinalText("﹃你好﹄", sourceText: "Hello") == "你好")
        #expect(StreamTextPipeline.sanitizeFinalText("\"Hello world\"", sourceText: "\"你好世界\"") == "\"Hello world\"")
        #expect(
            StreamTextPipeline.sanitizeFinalText("\"Hello\" and \"world\"", sourceText: "你好和世界")
                == "\"Hello\" and \"world\""
        )
    }

    @Test func sanitizeFinalTextPreservesBookTitlesAngleMarksAndInlineCodeBackticks() {
        #expect(StreamTextPipeline.sanitizeFinalText("《三体》", sourceText: "The Three-Body Problem") == "《三体》")
        #expect(StreamTextPipeline.sanitizeFinalText("〈注解〉", sourceText: "Annotation") == "〈注解〉")
        #expect(StreamTextPipeline.sanitizeFinalText("`foo`", sourceText: "foo") == "`foo`")

        // Extraneous outer quotation marks around title marks or inline code are stripped without harming inner delimiters.
        #expect(StreamTextPipeline.sanitizeFinalText("\"《三体》\"", sourceText: "The Three-Body Problem") == "《三体》")
        #expect(StreamTextPipeline.sanitizeFinalText("\"`foo`\"", sourceText: "foo") == "`foo`")
        // Book-title source is not treated as a quoted source, so extraneous ASCII quotes in output are still stripped.
        #expect(StreamTextPipeline.sanitizeFinalText("\"The Three-Body Problem\"", sourceText: "《三体》") == "The Three-Body Problem")
    }

    @Test func finishEmitsEmptyResultWhenSanitizedTextIsEmpty() {
        var updates: [StreamTextPipeline.Update] = []
        let pipeline = StreamTextPipeline(sourceText: "你好") { updates.append($0) }

        pipeline.append(.reasoning("Only thinking"))
        pipeline.append(.content("  </s> \n"))
        pipeline.finish()

        guard case let .failed(error)? = updates.last,
              case TranslationError.emptyResult = error
        else {
            Issue.record("Expected TranslationError.emptyResult when sanitized output is empty")
            return
        }
    }

    @Test func trailingFormatErrorIgnoredOnlyAtOrAboveThreshold() {
        var toleratedUpdates: [StreamTextPipeline.Update] = []
        let tolerated = StreamTextPipeline(sourceText: "你好世界") { toleratedUpdates.append($0) }
        tolerated.append(.content("\"12345678\""))
        tolerated.fail(StreamTransportError.malformedSSEFrame(detail: "trailing garbage"))

        if case let .completed(text)? = toleratedUpdates.last {
            #expect(text == "12345678")
        } else {
            Issue.record("Expected trailing format error to be ignored once >= 8 chars accumulated")
        }

        var shortUpdates: [StreamTextPipeline.Update] = []
        let shortPipeline = StreamTextPipeline(sourceText: "你好") { shortUpdates.append($0) }
        shortPipeline.append(.content("1234567"))
        shortPipeline.fail(StreamTransportError.malformedSSEFrame(detail: "bad frame"))

        if case let .failed(error)? = shortUpdates.last,
           case StreamTransportError.malformedSSEFrame = error {
            // Expected
        } else {
            Issue.record("Expected trailing format error to fail when < 8 chars accumulated")
        }
    }

    @Test func nonIgnorableErrorsAreNeverSwallowedEvenAfterLongContent() {
        let longText = "This is a complete translation with plenty of characters."

        var cancelUpdates: [StreamTextPipeline.Update] = []
        let cancelPipeline = StreamTextPipeline(sourceText: "src") { cancelUpdates.append($0) }
        cancelPipeline.append(.content(longText))
        cancelPipeline.fail(CancellationError())
        if case let .failed(error)? = cancelUpdates.last {
            #expect(error is CancellationError)
        } else {
            Issue.record("CancellationError must never be converted into .completed")
        }

        var apiUpdates: [StreamTextPipeline.Update] = []
        let apiPipeline = StreamTextPipeline(sourceText: "src") { apiUpdates.append($0) }
        apiPipeline.append(.content(longText))
        apiPipeline.fail(TranslationError.apiError(statusCode: 500, message: "Server error"))
        if case let .failed(error)? = apiUpdates.last,
           case .apiError(statusCode: 500, message: "Server error") = error as? TranslationError {
            // Expected
        } else {
            Issue.record("TranslationError.apiError must never be swallowed")
        }

        var limitUpdates: [StreamTextPipeline.Update] = []
        let limitPipeline = StreamTextPipeline(sourceText: "src") { limitUpdates.append($0) }
        limitPipeline.append(.content(longText))
        limitPipeline.fail(TranslationError.outputTokenLimitReached)
        if case let .truncated(partial)? = limitUpdates.last {
            #expect(partial == longText)
        } else {
            Issue.record("outputTokenLimitReached must transition to .truncated")
        }
    }

    @Test func stopPreservesPartialContentAndBlocksSubsequentMutations() {
        var updates: [StreamTextPipeline.Update] = []
        let pipeline = StreamTextPipeline(sourceText: "你好") { updates.append($0) }

        pipeline.append(.content("Partial "))
        pipeline.append(.content("answer"))
        pipeline.stop()
        pipeline.fail(CancellationError())
        pipeline.append(.content(" ignored"))

        #expect(pipeline.isTerminated)
        if case let .stopped(partial)? = updates.last {
            #expect(partial == "Partial answer")
        } else {
            Issue.record("Expected .stopped with preserved partial text")
        }
    }

    @Test func cancelTerminatesSilentlyWithoutEmitting() async {
        let clock = ManualClock()
        let gate = ManualSleepGate()
        var updates: [StreamTextPipeline.Update] = []

        let pipeline = StreamTextPipeline(
            configuration: .init(sourceText: "你好", throttleInterval: .milliseconds(200)),
            clock: { clock.now() },
            sleep: { try await gate.sleep($0) },
            onUpdate: { updates.append($0) }
        )

        pipeline.append(.content("Hello"))
        clock.advance(by: .milliseconds(20))
        pipeline.append(.content(" world"))
        await gate.waitUntilSleepScheduled(count: 1)

        pipeline.cancel()
        gate.releaseAll()
        await settleMainActor()

        #expect(pipeline.isTerminated)
        #expect(updates.count == 1)
    }

    private func settleMainActor() async {
        for _ in 0..<5 {
            await Task.yield()
        }
    }
}

// MARK: - Deterministic Concurrency Test Doubles

private final class ManualClock: Sendable {
    private let current = Mutex(ContinuousClock.now)

    func now() -> ContinuousClock.Instant {
        current.withLock { $0 }
    }

    func advance(by duration: Duration) {
        current.withLock { $0 = $0.advanced(by: duration) }
    }
}

private final class SleepHandle: Sendable {
    private enum State {
        case pending
        case waiting(CheckedContinuation<Void, any Error>)
        case resumed(Result<Void, any Error>)
    }

    private let state = Mutex<State>(.pending)

    func wait() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let earlyResult: Result<Void, any Error>? = state.withLock { state in
                    switch state {
                    case .pending:
                        state = .waiting(continuation)
                        return nil
                    case let .resumed(result):
                        return result
                    case .waiting:
                        return .success(())
                    }
                }
                if let earlyResult {
                    continuation.resume(with: earlyResult)
                }
            }
        } onCancel: {
            resolve(with: .failure(CancellationError()))
        }
    }

    func resolve(with result: Result<Void, any Error>) {
        let continuation: CheckedContinuation<Void, any Error>? = state.withLock { state in
            switch state {
            case .pending:
                state = .resumed(result)
                return nil
            case let .waiting(cont):
                state = .resumed(result)
                return cont
            case .resumed:
                return nil
            }
        }
        continuation?.resume(with: result)
    }
}

private final class ManualSleepGate: Sendable {
    private struct Storage {
        var handles: [SleepHandle] = []
        var durations: [Duration] = []
    }

    private let storage = Mutex(Storage())

    var requestedDurations: [Duration] {
        storage.withLock { $0.durations }
    }

    func sleep(_ duration: Duration) async throws {
        let handle = SleepHandle()
        storage.withLock {
            $0.durations.append(duration)
            $0.handles.append(handle)
        }
        try await handle.wait()
    }

    func waitUntilSleepScheduled(count: Int) async {
        while storage.withLock({ $0.durations.count < count }) {
            await Task.yield()
        }
    }

    func releaseAll() {
        let handles = storage.withLock { storage -> [SleepHandle] in
            let current = storage.handles
            storage.handles.removeAll()
            return current
        }
        for handle in handles {
            handle.resolve(with: .success(()))
        }
    }
}
