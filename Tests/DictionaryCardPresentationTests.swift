import Defaults
import Foundation
import SwiftUI
import Testing
@testable import MoePeek

@Suite(.serialized) struct DictionaryCardPresentationTests {
    @Test func showsHeadwordForShortEnglishTermsInDictionaryMode() {
        #expect(DictionaryHeadwordPolicy.shouldDisplayHeadword("raven", mode: .dictionary, sourceLanguage: "en"))
        #expect(DictionaryHeadwordPolicy.shouldDisplayHeadword("look up", mode: .dictionary, sourceLanguage: "en"))
        #expect(DictionaryHeadwordPolicy.shouldDisplayHeadword("  well-known  ", mode: .dictionary, sourceLanguage: "en"))

        let exactLimit = String(repeating: "a", count: 20)
        let overLimit = String(repeating: "a", count: 21)
        #expect(DictionaryHeadwordPolicy.shouldDisplayHeadword(exactLimit, mode: .dictionary, sourceLanguage: "en"))
        #expect(!DictionaryHeadwordPolicy.shouldDisplayHeadword(overLimit, mode: .dictionary, sourceLanguage: "en"))
    }

    @Test func enforcesSevenCharacterLimitForNonSpaceLanguages() {
        #expect(DictionaryHeadwordPolicy.shouldDisplayHeadword("釜底抽薪", mode: .dictionary, sourceLanguage: "zh-Hans"))
        #expect(DictionaryHeadwordPolicy.shouldDisplayHeadword("七个字以内的词", mode: .dictionary, sourceLanguage: "zh-Hans"))
        #expect(!DictionaryHeadwordPolicy.shouldDisplayHeadword("超过七个字的中文词条", mode: .dictionary, sourceLanguage: "zh-Hans"))

        #expect(DictionaryHeadwordPolicy.shouldDisplayHeadword("ありがとう", mode: .dictionary, sourceLanguage: "ja"))
        #expect(!DictionaryHeadwordPolicy.shouldDisplayHeadword("ありがとうございます", mode: .dictionary, sourceLanguage: "ja"))

        // Script fallback when source language is unknown.
        #expect(DictionaryHeadwordPolicy.shouldDisplayHeadword("破釜沉舟", mode: .dictionary, sourceLanguage: nil))
        #expect(!DictionaryHeadwordPolicy.shouldDisplayHeadword("超过七个字未知语种", mode: .dictionary, sourceLanguage: nil))
        #expect(DictionaryHeadwordPolicy.shouldDisplayHeadword("k8s", mode: .dictionary, sourceLanguage: nil))
    }

    @Test func hidesHeadwordOutsideDictionaryModeOrForInvalidInput() {
        #expect(!DictionaryHeadwordPolicy.shouldDisplayHeadword("raven", mode: .sentence, sourceLanguage: "en"))
        #expect(!DictionaryHeadwordPolicy.shouldDisplayHeadword("raven", mode: .translation, sourceLanguage: "en"))
        #expect(!DictionaryHeadwordPolicy.shouldDisplayHeadword(nil, mode: .dictionary, sourceLanguage: "en"))
        #expect(!DictionaryHeadwordPolicy.shouldDisplayHeadword("   ", mode: .dictionary, sourceLanguage: "en"))
        #expect(!DictionaryHeadwordPolicy.shouldDisplayHeadword("line1\nline2", mode: .dictionary, sourceLanguage: "en"))
    }

    @Test func showsEnglishPronunciationCapsulesOnlyForEnglishSource() {
        #expect(DictionaryHeadwordPolicy.showsEnglishPronunciation(sourceLanguage: "en"))
        #expect(DictionaryHeadwordPolicy.showsEnglishPronunciation(sourceLanguage: "en-US"))
        #expect(DictionaryHeadwordPolicy.showsEnglishPronunciation(sourceLanguage: "en_GB"))

        #expect(!DictionaryHeadwordPolicy.showsEnglishPronunciation(sourceLanguage: "zh-Hans"))
        #expect(!DictionaryHeadwordPolicy.showsEnglishPronunciation(sourceLanguage: "ja"))
        #expect(!DictionaryHeadwordPolicy.showsEnglishPronunciation(sourceLanguage: nil))
        #expect(!DictionaryHeadwordPolicy.showsEnglishPronunciation(sourceLanguage: ""))
    }

    @Test @MainActor func accentOverrideSpeakDoesNotMutateDefaultAccentPreference() async {
        let previousProvider = Defaults[.ttsProvider]
        let previousAccent = Defaults[.ttsAccent]
        Defaults[.ttsProvider] = YoudaoAudioTTSProvider.providerID
        Defaults[.ttsAccent] = .american
        defer {
            Defaults[.ttsProvider] = previousProvider
            Defaults[.ttsAccent] = previousAccent
        }

        let player = RecordingAudioPlayer()
        let youdao = YoudaoAudioTTSProvider(player: player)
        let registry = TTSProviderRegistry(providers: [youdao])
        let coordinator = TTSCoordinator(registry: registry)

        coordinator.speak("raven", language: "en", accent: .british)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(player.lastURL?.absoluteString.contains("type=1") == true)
        #expect(Defaults[.ttsAccent] == .american)

        coordinator.speak("raven", language: "en", accent: .american)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(player.lastURL?.absoluteString.contains("type=2") == true)
        #expect(Defaults[.ttsAccent] == .american)

        coordinator.stop()
    }

    @Test @MainActor func coordinatorTracksCurrentAccentAcrossAccentSwitchesAndStop() async {
        let previousProvider = Defaults[.ttsProvider]
        let previousAccent = Defaults[.ttsAccent]
        Defaults[.ttsProvider] = YoudaoAudioTTSProvider.providerID
        Defaults[.ttsAccent] = .american
        defer {
            Defaults[.ttsProvider] = previousProvider
            Defaults[.ttsAccent] = previousAccent
        }

        let player = RecordingAudioPlayer()
        player.suspendUntilStopped = true
        let youdao = YoudaoAudioTTSProvider(player: player)
        let coordinator = TTSCoordinator(registry: TTSProviderRegistry(providers: [youdao]))

        #expect(coordinator.currentAccent == nil)
        #expect(!coordinator.isPlaying("raven", accent: .american))
        #expect(!coordinator.isPlaying("raven", accent: .british))

        coordinator.speak("raven", language: "en", accent: .american)
        #expect(coordinator.currentText == "raven")
        #expect(coordinator.currentAccent == .american)
        #expect(coordinator.isPlaying("raven", accent: .american))
        #expect(!coordinator.isPlaying("raven", accent: .british))
        #expect(!coordinator.isPlaying("owl", accent: .american))

        // Immediate same-turn accent switch must highlight only the newly selected accent.
        coordinator.speak("raven", language: "en", accent: .british)
        #expect(coordinator.currentText == "raven")
        #expect(coordinator.currentAccent == .british)
        #expect(coordinator.isPlaying("raven", accent: .british))
        #expect(!coordinator.isPlaying("raven", accent: .american))

        // Switching to another card/text clears the previous headword's accent match.
        coordinator.speak("owl", language: "en", accent: .american)
        #expect(coordinator.currentText == "owl")
        #expect(coordinator.currentAccent == .american)
        #expect(coordinator.isPlaying("owl", accent: .american))
        #expect(!coordinator.isPlaying("raven", accent: .british))
        #expect(!coordinator.isPlaying("raven", accent: .american))

        coordinator.stop()
        #expect(coordinator.playbackState == .idle)
        #expect(coordinator.currentText == nil)
        #expect(coordinator.currentAccent == nil)
        #expect(!coordinator.isPlaying("owl", accent: .american))

        // Whitespace-only input must not leave a stale accent.
        coordinator.speak("   \n ", language: "en", accent: .british)
        #expect(coordinator.currentAccent == nil)
        #expect(!coordinator.isPlaying)
    }

    @Test @MainActor func autoPlayWordTracksDefaultAccentAndClearsAfterCompletion() async {
        let previousProvider = Defaults[.ttsProvider]
        let previousAccent = Defaults[.ttsAccent]
        let previousAutoSource = Defaults[.ttsAutoPlaySource]
        let previousAutoWord = Defaults[.ttsAutoPlayWordAudio]
        Defaults[.ttsProvider] = YoudaoAudioTTSProvider.providerID
        Defaults[.ttsAccent] = .british
        Defaults[.ttsAutoPlaySource] = false
        Defaults[.ttsAutoPlayWordAudio] = true
        defer {
            Defaults[.ttsProvider] = previousProvider
            Defaults[.ttsAccent] = previousAccent
            Defaults[.ttsAutoPlaySource] = previousAutoSource
            Defaults[.ttsAutoPlayWordAudio] = previousAutoWord
        }

        let player = RecordingAudioPlayer()
        player.suspendUntilStopped = true
        let youdao = YoudaoAudioTTSProvider(player: player)
        let coordinator = TTSCoordinator(registry: TTSProviderRegistry(providers: [youdao]))

        let triggered = coordinator.autoPlayWordIfEligible(
            "  raven  ",
            language: "en",
            isDictionaryWord: true,
            generation: 1
        )
        #expect(triggered)
        #expect(coordinator.currentText == "raven")
        #expect(coordinator.currentAccent == .british)
        #expect(coordinator.isPlaying("raven", accent: .british))
        #expect(!coordinator.isPlaying("raven", accent: .american))

        #expect(await eventually { player.isSuspended })
        player.finish()
        #expect(await eventually { !coordinator.isPlaying })

        #expect(coordinator.playbackState == .idle)
        #expect(coordinator.currentText == nil)
        #expect(coordinator.currentAccent == nil)
        #expect(!coordinator.isPlaying("raven", accent: .british))
    }

    @Test @MainActor func currentAccentPersistsAcrossAppleFallbackAndClearsOnFinish() async {
        let previousProvider = Defaults[.ttsProvider]
        let previousAccent = Defaults[.ttsAccent]
        Defaults[.ttsProvider] = YoudaoAudioTTSProvider.providerID
        Defaults[.ttsAccent] = .american
        defer {
            Defaults[.ttsProvider] = previousProvider
            Defaults[.ttsAccent] = previousAccent
        }

        let player = RecordingAudioPlayer()
        player.nextError = TTSError.networkError("Offline")
        let youdao = YoudaoAudioTTSProvider(player: player)
        let apple = FallbackAppleTTSProvider()
        apple.suspendUntilFinished = true
        let coordinator = TTSCoordinator(registry: TTSProviderRegistry(providers: [youdao, apple]))

        coordinator.speak("raven", language: "en", accent: .british)
        #expect(await eventually { coordinator.playbackState == .playing(providerID: AppleTTSProvider.providerID) })

        #expect(coordinator.currentText == "raven")
        #expect(coordinator.currentAccent == .british)
        #expect(coordinator.isPlaying("raven", accent: .british))
        #expect(!coordinator.isPlaying("raven", accent: .american))
        #expect(apple.lastAccent == .british)

        apple.finish()
        #expect(await eventually { !coordinator.isPlaying })

        #expect(coordinator.playbackState == .idle)
        #expect(coordinator.currentText == nil)
        #expect(coordinator.currentAccent == nil)
        #expect(!coordinator.isPlaying("raven", accent: .british))
    }

    @MainActor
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

@MainActor
private final class RecordingAudioPlayer: AudioStreamPlayer {
    var lastURL: URL?
    var nextError: Error?
    var suspendUntilStopped = false
    private var pendingContinuation: CheckedContinuation<Void, Error>?

    var isSuspended: Bool {
        pendingContinuation != nil
    }

    func play(url: URL, rate: Float) async throws {
        lastURL = url
        if let error = nextError {
            throw error
        }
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
        let continuation = pendingContinuation
        pendingContinuation = nil
        continuation?.resume(throwing: CancellationError())
    }
}

@MainActor
private final class FallbackAppleTTSProvider: TTSProvider {
    nonisolated let id = AppleTTSProvider.providerID
    nonisolated let displayName = "Fallback Apple TTS"
    nonisolated let iconSystemName = "apple.logo"
    nonisolated let isAvailable = true
    var isConfigured: Bool { true }

    var suspendUntilFinished = false
    private(set) var lastAccent: TTSAccent?
    private var pendingContinuation: CheckedContinuation<Void, Error>?

    func speak(_ text: String, language: String, accent: TTSAccent, rate: Float) async throws {
        lastAccent = accent
        if suspendUntilFinished {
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
        let continuation = pendingContinuation
        pendingContinuation = nil
        continuation?.resume(throwing: CancellationError())
    }

    func makeSettingsView() -> AnyView {
        AnyView(EmptyView())
    }
}
