import Foundation
import Testing
@testable import MoePeek

#if canImport(Translation)
@preconcurrency import Translation

@Suite struct AppleTranslationAvailabilityTests {
    @Test func returnsInstalledImmediatelyWithoutWarmupOrRetry() async throws {
        let state = ProbeState(responses: [.installed])

        let status = try await AppleTranslationAvailability.resolveStatus(
            check: { await state.nextStatus() },
            warmUp: { await state.recordWarmUp() },
            sleep: { await state.recordSleep($0) },
            retryDelays: [.milliseconds(150), .milliseconds(300)]
        )

        #expect(status == .installed)
        #expect(await state.checkCount == 1)
        #expect(await state.warmUpCount == 0)
        #expect(await state.recordedSleeps.isEmpty)
    }

    @Test func returnsUnsupportedImmediatelyWithoutWarmupOrRetry() async throws {
        let state = ProbeState(responses: [.unsupported])

        let status = try await AppleTranslationAvailability.resolveStatus(
            check: { await state.nextStatus() },
            warmUp: { await state.recordWarmUp() },
            sleep: { await state.recordSleep($0) },
            retryDelays: [.milliseconds(150), .milliseconds(300)]
        )

        #expect(status == .unsupported)
        #expect(await state.checkCount == 1)
        #expect(await state.warmUpCount == 0)
        #expect(await state.recordedSleeps.isEmpty)
    }

    @Test func recoversFromColdStartSupportedOnFirstRetry() async throws {
        let state = ProbeState(responses: [.supported, .installed])

        let status = try await AppleTranslationAvailability.resolveStatus(
            check: { await state.nextStatus() },
            warmUp: { await state.recordWarmUp() },
            sleep: { await state.recordSleep($0) },
            retryDelays: [.milliseconds(150), .milliseconds(300)]
        )

        #expect(status == .installed)
        #expect(await state.checkCount == 2)
        #expect(await state.warmUpCount == 1)
        #expect(await state.recordedSleeps == [.milliseconds(150)])
    }

    @Test func recoversFromColdStartSupportedOnSecondRetry() async throws {
        let state = ProbeState(responses: [.supported, .supported, .installed])

        let status = try await AppleTranslationAvailability.resolveStatus(
            check: { await state.nextStatus() },
            warmUp: { await state.recordWarmUp() },
            sleep: { await state.recordSleep($0) },
            retryDelays: [.milliseconds(150), .milliseconds(300)]
        )

        #expect(status == .installed)
        #expect(await state.checkCount == 3)
        #expect(await state.warmUpCount == 1)
        #expect(await state.recordedSleeps == [.milliseconds(150), .milliseconds(300)])
    }

    @Test func returnsSupportedWhenPackRemainsUninstalledAfterAllRetries() async throws {
        let state = ProbeState(responses: [.supported, .supported, .supported])

        let status = try await AppleTranslationAvailability.resolveStatus(
            check: { await state.nextStatus() },
            warmUp: { await state.recordWarmUp() },
            sleep: { await state.recordSleep($0) },
            retryDelays: [.milliseconds(150), .milliseconds(300)]
        )

        #expect(status == .supported)
        #expect(await state.checkCount == 3)
        #expect(await state.warmUpCount == 1)
        #expect(await state.recordedSleeps == [.milliseconds(150), .milliseconds(300)])
    }

    @Test func cancellationDuringRetryBackoffThrowsCancellationError() async {
        let state = ProbeState(responses: [.supported, .installed])
        let sleepStarted = SignalBox()

        let task = Task {
            try await AppleTranslationAvailability.resolveStatus(
                check: { await state.nextStatus() },
                warmUp: { await state.recordWarmUp() },
                sleep: { delay in
                    await state.recordSleep(delay)
                    await sleepStarted.signal()
                    try await Task.sleep(for: .seconds(10))
                },
                retryDelays: [.milliseconds(150), .milliseconds(300)]
            )
        }

        await sleepStarted.wait()
        task.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
        #expect(await state.checkCount == 1)
        #expect(await state.warmUpCount == 1)
    }
}

private actor ProbeState {
    private let responses: [LanguageAvailability.Status]
    private(set) var checkCount = 0
    private(set) var warmUpCount = 0
    private(set) var recordedSleeps: [Duration] = []

    init(responses: [LanguageAvailability.Status]) {
        self.responses = responses
    }

    func nextStatus() -> LanguageAvailability.Status {
        let index = min(checkCount, responses.count - 1)
        checkCount += 1
        return responses[index]
    }

    func recordWarmUp() {
        warmUpCount += 1
    }

    func recordSleep(_ duration: Duration) {
        recordedSleeps.append(duration)
    }
}

private actor SignalBox {
    private var signaled = false
    private var waiter: CheckedContinuation<Void, Never>?

    func signal() {
        signaled = true
        waiter?.resume()
        waiter = nil
    }

    func wait() async {
        if signaled { return }
        await withCheckedContinuation { waiter = $0 }
    }
}
#endif
