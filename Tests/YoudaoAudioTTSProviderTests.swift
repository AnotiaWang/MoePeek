import AVFoundation
import Defaults
import Foundation
import SwiftUI
import Testing
@testable import MoePeek

@Suite(.serialized)
@MainActor
struct YoudaoAudioTTSProviderTests {
    // MARK: - URL Construction & Encoding

    @Test func buildAudioURLUsesAccentTypeAndNormalizedEnglishLanguage() throws {
        let usURL = try YoudaoAudioTTSProvider.buildAudioURL(
            text: "  serendipity \n",
            language: "en-US",
            accent: .american
        )
        #expect(usURL.absoluteString == "https://dict.youdao.com/dictvoice?audio=serendipity&le=en&type=2")

        let ukURL = try YoudaoAudioTTSProvider.buildAudioURL(
            text: "colour",
            language: "EN_gb",
            accent: .british
        )
        #expect(ukURL.absoluteString == "https://dict.youdao.com/dictvoice?audio=colour&le=en&type=1")
    }

    @Test func buildAudioURLStrictlyEncodesSpecialCharacters() throws {
        let plusURL = try YoudaoAudioTTSProvider.buildAudioURL(
            text: "C++",
            language: "en",
            accent: .american
        )
        #expect(plusURL.absoluteString == "https://dict.youdao.com/dictvoice?audio=C%2B%2B&le=en&type=2")

        let ampURL = try YoudaoAudioTTSProvider.buildAudioURL(
            text: "R&D",
            language: "en",
            accent: .british
        )
        #expect(ampURL.absoluteString == "https://dict.youdao.com/dictvoice?audio=R%26D&le=en&type=1")

        let complexURL = try YoudaoAudioTTSProvider.buildAudioURL(
            text: "a+b&c=d#e?f 100%",
            language: "en",
            accent: .american
        )
        #expect(
            complexURL.absoluteString
                == "https://dict.youdao.com/dictvoice?audio=a%2Bb%26c%3Dd%23e%3Ff%20100%25&le=en&type=2"
        )
    }

    @Test func enforcesLengthLanguageAndEmptyTextGuards() async throws {
        let atLimit = String(repeating: "a", count: YoudaoAudioTTSProvider.maxTextLength)
        _ = try YoudaoAudioTTSProvider.buildAudioURL(text: atLimit, language: "en", accent: .american)

        let overLimit = String(repeating: "a", count: YoudaoAudioTTSProvider.maxTextLength + 1)
        #expect(throws: TTSError.textTooLong(maxLength: YoudaoAudioTTSProvider.maxTextLength)) {
            _ = try YoudaoAudioTTSProvider.buildAudioURL(text: overLimit, language: "en", accent: .american)
        }

        for unsupported in ["zh-Hans", "zh-Hant", "ja", "de", "auto", ""] {
            #expect(!YoudaoAudioTTSProvider.supports(language: unsupported))
            #expect(throws: TTSError.unsupportedLanguage(unsupported)) {
                _ = try YoudaoAudioTTSProvider.buildAudioURL(text: "hello", language: unsupported, accent: .american)
            }
        }

        let mockPlayer = MockAudioStreamPlayer()
        let provider = YoudaoAudioTTSProvider(player: mockPlayer)
        try await provider.speak("   \n\t ", language: "en", accent: .american, rate: 1.0)
        #expect(mockPlayer.requests.isEmpty)
    }

    @Test func speakClampsPlaybackRateToValidRange() async throws {
        let mockPlayer = MockAudioStreamPlayer()
        let provider = YoudaoAudioTTSProvider(player: mockPlayer)

        try await provider.speak("slow", language: "en", accent: .american, rate: 0.1)
        try await provider.speak("normal", language: "en", accent: .american, rate: 1.25)
        try await provider.speak("fast", language: "en", accent: .american, rate: 3.0)

        #expect(mockPlayer.requests.map(\.rate) == [0.5, 1.25, 2.0])
    }

    // MARK: - Automatic Fallback & Race Safety

    @Test func coordinatorFallsBackToAppleOnYoudaoFailures() async {
        let previousProvider = Defaults[.ttsProvider]
        let previousAccent = Defaults[.ttsAccent]
        let previousRate = Defaults[.ttsSpeechRate]
        let previousLangRates = Defaults[.ttsLanguageRates]
        Defaults[.ttsProvider] = YoudaoAudioTTSProvider.providerID
        Defaults[.ttsAccent] = .american
        Defaults[.ttsSpeechRate] = 1.0
        Defaults[.ttsLanguageRates] = [:]
        defer {
            Defaults[.ttsProvider] = previousProvider
            Defaults[.ttsAccent] = previousAccent
            Defaults[.ttsSpeechRate] = previousRate
            Defaults[.ttsLanguageRates] = previousLangRates
        }

        let scenarios: [(text: String, language: String, playerError: Error?)] = [
            (String(repeating: "w", count: 601), "en", nil),
            ("你好世界", "zh-Hans", nil),
            ("timeout", "en", TTSError.networkError("Timed out")),
            ("broken", "en", TTSError.playbackFailed("HTTP 500")),
        ]

        for scenario in scenarios {
            let mockPlayer = MockAudioStreamPlayer()
            mockPlayer.nextError = scenario.playerError
            let youdao = YoudaoAudioTTSProvider(player: mockPlayer)
            let mockApple = MockAppleTTSProvider()
            let registry = TTSProviderRegistry(providers: [youdao, mockApple])
            let coordinator = TTSCoordinator(registry: registry)

            coordinator.speak(scenario.text, language: scenario.language)
            #expect(await eventually { !coordinator.isPlaying && !mockApple.spokenCalls.isEmpty })

            #expect(mockApple.spokenCalls.count == 1)
            #expect(mockApple.spokenCalls.first?.text == scenario.text)
            #expect(mockApple.spokenCalls.first?.language == scenario.language)
            #expect(coordinator.playbackState == .idle)
            #expect(coordinator.currentText == nil)
        }
    }

    @Test func stopDuringYoudaoPlaybackDoesNotTriggerAppleFallback() async {
        let previousProvider = Defaults[.ttsProvider]
        Defaults[.ttsProvider] = YoudaoAudioTTSProvider.providerID
        defer { Defaults[.ttsProvider] = previousProvider }

        let mockPlayer = MockAudioStreamPlayer()
        mockPlayer.suspendUntilStopped = true
        let youdao = YoudaoAudioTTSProvider(player: mockPlayer)
        let mockApple = MockAppleTTSProvider()
        let coordinator = TTSCoordinator(registry: TTSProviderRegistry(providers: [youdao, mockApple]))

        coordinator.speak("serendipity", language: "en")
        #expect(await eventually { mockPlayer.requests.count == 1 })
        #expect(coordinator.playbackState == .playing(providerID: YoudaoAudioTTSProvider.providerID))

        coordinator.stop()
        try? await Task.sleep(for: .milliseconds(30))

        #expect(mockPlayer.stopCallCount >= 1)
        #expect(mockApple.spokenCalls.isEmpty)
        #expect(coordinator.playbackState == .idle)
        #expect(coordinator.currentText == nil)
        #expect(coordinator.currentAccent == nil)
    }

    @Test func stopDuringAppleFallbackStopsActiveAppleProvider() async {
        let previousProvider = Defaults[.ttsProvider]
        Defaults[.ttsProvider] = YoudaoAudioTTSProvider.providerID
        defer { Defaults[.ttsProvider] = previousProvider }

        let mockPlayer = MockAudioStreamPlayer()
        mockPlayer.nextError = TTSError.networkError("Offline")
        let youdao = YoudaoAudioTTSProvider(player: mockPlayer)
        let mockApple = MockAppleTTSProvider()
        mockApple.suspendUntilStopped = true
        let coordinator = TTSCoordinator(registry: TTSProviderRegistry(providers: [youdao, mockApple]))

        coordinator.speak("offline", language: "en")
        #expect(await eventually { mockApple.spokenCalls.count == 1 })
        #expect(coordinator.playbackState == .playing(providerID: AppleTTSProvider.providerID))

        coordinator.stop()
        try? await Task.sleep(for: .milliseconds(30))

        #expect(mockApple.stopCallCount == 1)
        #expect(coordinator.playbackState == .idle)
        #expect(coordinator.currentText == nil)
        #expect(coordinator.currentAccent == nil)
    }

    @Test func rapidReSpeakCancelsPreviousWithoutTriggeringFallbackOrClobberingState() async {
        let previousProvider = Defaults[.ttsProvider]
        Defaults[.ttsProvider] = YoudaoAudioTTSProvider.providerID
        defer { Defaults[.ttsProvider] = previousProvider }

        let mockPlayer = MockAudioStreamPlayer()
        mockPlayer.suspendUntilStopped = true
        let youdao = YoudaoAudioTTSProvider(player: mockPlayer)
        let mockApple = MockAppleTTSProvider()
        let coordinator = TTSCoordinator(registry: TTSProviderRegistry(providers: [youdao, mockApple]))

        coordinator.speak("first", language: "en")
        #expect(await eventually { mockPlayer.requests.count == 1 })

        mockPlayer.suspendUntilStopped = false
        coordinator.speak("second", language: "en")
        #expect(await eventually { mockPlayer.requests.count == 2 && !coordinator.isPlaying })

        #expect(mockApple.spokenCalls.isEmpty)
        #expect(mockPlayer.requests.last?.url.absoluteString.contains("audio=second") == true)
        #expect(coordinator.playbackState == .idle)
        #expect(coordinator.currentText == nil)
    }

    @Test func explicitAccentOverrideDoesNotMutateGlobalDefault() async {
        let previousProvider = Defaults[.ttsProvider]
        let previousAccent = Defaults[.ttsAccent]
        Defaults[.ttsProvider] = YoudaoAudioTTSProvider.providerID
        Defaults[.ttsAccent] = .american
        defer {
            Defaults[.ttsProvider] = previousProvider
            Defaults[.ttsAccent] = previousAccent
        }

        let mockPlayer = MockAudioStreamPlayer()
        let youdao = YoudaoAudioTTSProvider(player: mockPlayer)
        let mockApple = MockAppleTTSProvider()
        let coordinator = TTSCoordinator(registry: TTSProviderRegistry(providers: [youdao, mockApple]))

        coordinator.speak("colour", language: "en", accent: .british)
        #expect(await eventually { mockPlayer.requests.count == 1 && !coordinator.isPlaying })

        #expect(mockPlayer.requests.first?.url.absoluteString.hasSuffix("&type=1") == true)
        #expect(Defaults[.ttsAccent] == .american)
    }

    // MARK: - Reserved autoPlayWordAudio Conflict Matrix

    @Test func autoPlayWordIfEligibleRespectsPriorityAndDeduplication() async {
        let previousProvider = Defaults[.ttsProvider]
        let previousAutoSource = Defaults[.ttsAutoPlaySource]
        let previousAutoWord = Defaults[.ttsAutoPlayWordAudio]
        Defaults[.ttsProvider] = YoudaoAudioTTSProvider.providerID
        Defaults[.ttsAutoPlaySource] = false
        Defaults[.ttsAutoPlayWordAudio] = false
        defer {
            Defaults[.ttsProvider] = previousProvider
            Defaults[.ttsAutoPlaySource] = previousAutoSource
            Defaults[.ttsAutoPlayWordAudio] = previousAutoWord
        }

        let mockPlayer = MockAudioStreamPlayer()
        let youdao = YoudaoAudioTTSProvider(player: mockPlayer)
        let mockApple = MockAppleTTSProvider()
        let coordinator = TTSCoordinator(registry: TTSProviderRegistry(providers: [youdao, mockApple]))

        // Disabled by default
        #expect(!coordinator.autoPlayWordIfEligible("apple", language: "en", isDictionaryWord: true, generation: 1))

        Defaults[.ttsAutoPlayWordAudio] = true

        // Restored session must not auto-play
        #expect(!coordinator.autoPlayWordIfEligible("apple", language: "en", isDictionaryWord: true, generation: 1, isRestoredSession: true))

        // Yields when ttsAutoPlaySource is enabled
        Defaults[.ttsAutoPlaySource] = true
        #expect(!coordinator.autoPlayWordIfEligible("apple", language: "en", isDictionaryWord: true, generation: 1))
        Defaults[.ttsAutoPlaySource] = false

        // Non-dictionary or non-English inputs are skipped
        #expect(!coordinator.autoPlayWordIfEligible("hello world", language: "en", isDictionaryWord: false, generation: 1))
        #expect(!coordinator.autoPlayWordIfEligible("苹果", language: "zh-Hans", isDictionaryWord: true, generation: 1))

        // Valid English dictionary word plays once per generation
        #expect(coordinator.autoPlayWordIfEligible("apple", language: "en", isDictionaryWord: true, generation: 1))
        #expect(!coordinator.autoPlayWordIfEligible("apple", language: "en", isDictionaryWord: true, generation: 1))
        #expect(await eventually { mockPlayer.requests.count == 1 && !coordinator.isPlaying })

        // Next generation plays again
        #expect(coordinator.autoPlayWordIfEligible("banana", language: "en-US", isDictionaryWord: true, generation: 2))
        #expect(await eventually { mockPlayer.requests.count == 2 && !coordinator.isPlaying })
        #expect(mockPlayer.requests.last?.url.absoluteString.contains("audio=banana") == true)
    }

    // MARK: - AVAudioStreamPlayer Lifecycle Smoke Tests

    @Test func avAudioStreamPlayerFailsCleanlyOnMissingFile() async {
        let player = AVAudioStreamPlayer(startupTimeout: .milliseconds(500), stallTimeout: .milliseconds(250))
        let missingURL = URL(fileURLWithPath: "/tmp/moepeek-nonexistent-\(UUID().uuidString).mp3")

        do {
            try await player.play(url: missingURL, rate: 1.0)
            Issue.record("Expected playback to fail for a nonexistent local file")
        } catch let error as TTSError {
            switch error {
            case .playbackFailed, .networkError:
                break
            default:
                Issue.record("Unexpected TTSError: \(error)")
            }
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }
    }

    @Test func avAudioStreamPlayerCancelsPromptlyWhenStopped() async {
        let player = AVAudioStreamPlayer(startupTimeout: .seconds(10), stallTimeout: .seconds(10))
        let missingURL = URL(fileURLWithPath: "/tmp/moepeek-cancel-\(UUID().uuidString).mp3")

        let task = Task { @MainActor in
            try await player.play(url: missingURL, rate: 1.0)
        }
        await Task.yield()
        player.stop()

        do {
            try await task.value
            Issue.record("Expected CancellationError or failure after stop()")
        } catch is CancellationError {
            // Expected cancellation path
        } catch is TTSError {
            // Also acceptable if AVPlayerItem failed before stop() ran
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func avAudioStreamPlayerWaitingAfterPlayingTimesOutOrRecovers() async throws {
        let dummyURL = try #require(URL(string: "https://dict.youdao.com/dictvoice?audio=stall&le=en&type=2"))

        // Recovery before stall timeout keeps playback alive.
        let recoveringPlayer = AVAudioStreamPlayer(
            startupTimeout: .seconds(10),
            stallTimeout: .milliseconds(80),
            autoStartPlayback: false
        )
        let recoveryTask = Task { @MainActor in
            try await recoveringPlayer.play(url: dummyURL, rate: 1.0)
        }
        #expect(await eventually { recoveringPlayer.hasActivePlaybackForTesting })

        recoveringPlayer.handleTimeControlStatusForTesting(.playing)
        recoveringPlayer.handleTimeControlStatusForTesting(.waitingToPlayAtSpecifiedRate)
        try? await Task.sleep(for: .milliseconds(20))
        recoveringPlayer.handleTimeControlStatusForTesting(.playing)
        try? await Task.sleep(for: .milliseconds(120))

        #expect(recoveringPlayer.hasActivePlaybackForTesting)
        recoveringPlayer.stop()
        do {
            try await recoveryTask.value
            Issue.record("Expected CancellationError after explicit stop()")
        } catch is CancellationError {
            // Expected
        }

        // Prolonged waiting after playback started fails with networkError.
        let stalledPlayer = AVAudioStreamPlayer(
            startupTimeout: .seconds(10),
            stallTimeout: .milliseconds(60),
            autoStartPlayback: false
        )
        let stallTask = Task { @MainActor in
            try await stalledPlayer.play(url: dummyURL, rate: 1.0)
        }
        #expect(await eventually { stalledPlayer.hasActivePlaybackForTesting })

        stalledPlayer.handleTimeControlStatusForTesting(.playing)
        stalledPlayer.handleTimeControlStatusForTesting(.waitingToPlayAtSpecifiedRate)
        // Duplicate waiting status must not prevent timeout.
        stalledPlayer.handleTimeControlStatusForTesting(.waitingToPlayAtSpecifiedRate)

        do {
            try await stallTask.value
            Issue.record("Expected stall timeout failure")
        } catch let error as TTSError {
            #expect(error == .networkError("Audio playback stalled"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func avAudioStreamPlayerStallTimeoutTriggersAppleFallback() async {
        let previousProvider = Defaults[.ttsProvider]
        let previousAccent = Defaults[.ttsAccent]
        Defaults[.ttsProvider] = YoudaoAudioTTSProvider.providerID
        Defaults[.ttsAccent] = .american
        defer {
            Defaults[.ttsProvider] = previousProvider
            Defaults[.ttsAccent] = previousAccent
        }

        let avPlayer = AVAudioStreamPlayer(
            startupTimeout: .seconds(10),
            stallTimeout: .milliseconds(60),
            autoStartPlayback: false
        )
        let youdao = YoudaoAudioTTSProvider(player: avPlayer)
        let mockApple = MockAppleTTSProvider()
        mockApple.suspendUntilStopped = true
        let coordinator = TTSCoordinator(registry: TTSProviderRegistry(providers: [youdao, mockApple]))

        coordinator.speak("serendipity", language: "en", accent: .british)
        #expect(await eventually { avPlayer.hasActivePlaybackForTesting })
        #expect(coordinator.currentAccent == .british)
        #expect(coordinator.isPlaying("serendipity", accent: .british))

        avPlayer.handleTimeControlStatusForTesting(.playing)
        avPlayer.handleTimeControlStatusForTesting(.waitingToPlayAtSpecifiedRate)

        #expect(await eventually { mockApple.spokenCalls.count == 1 })
        #expect(mockApple.spokenCalls.first?.text == "serendipity")
        #expect(mockApple.spokenCalls.first?.accent == .british)
        #expect(coordinator.playbackState == .playing(providerID: AppleTTSProvider.providerID))
        #expect(coordinator.currentAccent == .british)
        #expect(coordinator.isPlaying("serendipity", accent: .british))
        #expect(!coordinator.isPlaying("serendipity", accent: .american))

        mockApple.finish()
        #expect(await eventually { !coordinator.isPlaying })
        #expect(coordinator.playbackState == .idle)
        #expect(coordinator.currentText == nil)
        #expect(coordinator.currentAccent == nil)
    }

    @Test func avAudioStreamPlayerExternalPauseAfterPlayingFailsAndFallsBackToApple() async throws {
        let dummyURL = try #require(URL(string: "https://dict.youdao.com/dictvoice?audio=pause&le=en&type=2"))

        // Direct player check: pre-start .paused is ignored, post-start .paused fails immediately.
        let directPlayer = AVAudioStreamPlayer(
            startupTimeout: .seconds(10),
            stallTimeout: .seconds(10),
            autoStartPlayback: false
        )
        let directTask = Task { @MainActor in
            try await directPlayer.play(url: dummyURL, rate: 1.0)
        }
        #expect(await eventually { directPlayer.hasActivePlaybackForTesting })

        directPlayer.handleTimeControlStatusForTesting(.paused)
        #expect(directPlayer.hasActivePlaybackForTesting)

        directPlayer.handleTimeControlStatusForTesting(.playing)
        directPlayer.handleTimeControlStatusForTesting(.paused)

        do {
            try await directTask.value
            Issue.record("Expected interruption error after external pause")
        } catch let error as TTSError {
            #expect(error == .playbackFailed("Audio playback interrupted"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        // Coordinator end-to-end check: external pause triggers Apple TTS fallback.
        let previousProvider = Defaults[.ttsProvider]
        let previousAccent = Defaults[.ttsAccent]
        Defaults[.ttsProvider] = YoudaoAudioTTSProvider.providerID
        Defaults[.ttsAccent] = .american
        defer {
            Defaults[.ttsProvider] = previousProvider
            Defaults[.ttsAccent] = previousAccent
        }

        let avPlayer = AVAudioStreamPlayer(
            startupTimeout: .seconds(10),
            stallTimeout: .seconds(10),
            autoStartPlayback: false
        )
        let youdao = YoudaoAudioTTSProvider(player: avPlayer)
        let mockApple = MockAppleTTSProvider()
        mockApple.suspendUntilStopped = true
        let coordinator = TTSCoordinator(registry: TTSProviderRegistry(providers: [youdao, mockApple]))

        coordinator.speak("bluetooth", language: "en", accent: .american)
        #expect(await eventually { avPlayer.hasActivePlaybackForTesting })

        avPlayer.handleTimeControlStatusForTesting(.playing)
        avPlayer.handleTimeControlStatusForTesting(.paused)

        #expect(await eventually { mockApple.spokenCalls.count == 1 })
        #expect(mockApple.spokenCalls.first?.text == "bluetooth")
        #expect(mockApple.spokenCalls.first?.accent == .american)
        #expect(coordinator.playbackState == .playing(providerID: AppleTTSProvider.providerID))
        #expect(coordinator.currentAccent == .american)
        #expect(coordinator.isPlaying("bluetooth", accent: .american))

        mockApple.finish()
        #expect(await eventually { !coordinator.isPlaying })
        #expect(coordinator.playbackState == .idle)
        #expect(coordinator.currentText == nil)
        #expect(coordinator.currentAccent == nil)
    }

    @Test func avAudioStreamPlayerExplicitStopAfterPlayingDoesNotTriggerAppleFallback() async {
        let previousProvider = Defaults[.ttsProvider]
        Defaults[.ttsProvider] = YoudaoAudioTTSProvider.providerID
        defer { Defaults[.ttsProvider] = previousProvider }

        let avPlayer = AVAudioStreamPlayer(
            startupTimeout: .seconds(10),
            stallTimeout: .seconds(10),
            autoStartPlayback: false
        )
        let youdao = YoudaoAudioTTSProvider(player: avPlayer)
        let mockApple = MockAppleTTSProvider()
        let coordinator = TTSCoordinator(registry: TTSProviderRegistry(providers: [youdao, mockApple]))

        coordinator.speak("manual", language: "en", accent: .american)
        #expect(await eventually { avPlayer.hasActivePlaybackForTesting })

        avPlayer.handleTimeControlStatusForTesting(.playing)
        coordinator.stop()
        try? await Task.sleep(for: .milliseconds(30))

        #expect(!avPlayer.hasActivePlaybackForTesting)
        #expect(mockApple.spokenCalls.isEmpty)
        #expect(coordinator.playbackState == .idle)
        #expect(coordinator.currentText == nil)
        #expect(coordinator.currentAccent == nil)
    }

    // MARK: - Helper

    private func eventually(
        timeout: Duration = .seconds(2),
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }
}

// MARK: - Test Doubles

@MainActor
private final class MockAudioStreamPlayer: AudioStreamPlayer {
    struct Request: Equatable {
        let url: URL
        let rate: Float
    }

    private(set) var requests: [Request] = []
    private(set) var stopCallCount = 0
    var nextError: Error?
    var suspendUntilStopped = false
    private var pendingContinuation: CheckedContinuation<Void, Error>?

    func play(url: URL, rate: Float) async throws {
        requests.append(Request(url: url, rate: rate))
        if let error = nextError {
            throw error
        }
        if suspendUntilStopped {
            try await withCheckedThrowingContinuation { continuation in
                pendingContinuation = continuation
            }
        }
    }

    func stop() {
        stopCallCount += 1
        let continuation = pendingContinuation
        pendingContinuation = nil
        continuation?.resume(throwing: CancellationError())
    }
}

@MainActor
private final class MockAppleTTSProvider: TTSProvider {
    struct SpokenCall: Equatable {
        let text: String
        let language: String
        let accent: TTSAccent
        let rate: Float
    }

    nonisolated let id = AppleTTSProvider.providerID
    nonisolated let displayName = "Mock Apple TTS"
    nonisolated let iconSystemName = "apple.logo"
    nonisolated let isAvailable = true
    var isConfigured: Bool { true }

    private(set) var spokenCalls: [SpokenCall] = []
    private(set) var stopCallCount = 0
    var suspendUntilStopped = false
    private var pendingContinuation: CheckedContinuation<Void, Error>?

    func speak(_ text: String, language: String, accent: TTSAccent, rate: Float) async throws {
        spokenCalls.append(SpokenCall(text: text, language: language, accent: accent, rate: rate))
        if suspendUntilStopped {
            try await withCheckedThrowingContinuation { continuation in
                pendingContinuation = continuation
            }
        }
    }

    func finish() {
        let continuation = pendingContinuation
        pendingContinuation = nil
        continuation?.resume(returning: ())
    }

    func stop() {
        stopCallCount += 1
        let continuation = pendingContinuation
        pendingContinuation = nil
        continuation?.resume(throwing: CancellationError())
    }

    func makeSettingsView() -> AnyView {
        AnyView(EmptyView())
    }
}
