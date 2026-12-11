import Defaults
import Foundation
import Observation

@MainActor @Observable
final class TTSCoordinator {
    enum PlaybackState: Equatable {
        case idle
        case loading
        case playing(providerID: String)
        case error(String)
    }

    private(set) var playbackState: PlaybackState = .idle
    /// The text currently being spoken, used to scope UI state per-button.
    private(set) var currentText: String?
    /// The resolved accent for the active utterance, used to scope US/UK pronunciation controls.
    private(set) var currentAccent: TTSAccent?
    private var speakTask: Task<Void, Never>?
    private var activePlaybackProvider: (any TTSProvider)?
    /// Monotonically increasing generation token preventing stale async tasks from
    /// clearing a newer task handle or triggering fallback after stop/re-speak.
    private var playbackGeneration: UInt64 = 0
    /// Last translation generation that triggered dictionary word auto-pronunciation.
    private var lastAutoPlayedWordGeneration: Int?

    private let registry: TTSProviderRegistry

    init(registry: TTSProviderRegistry) {
        self.registry = registry
    }

    func speak(_ text: String, language: String, accent: TTSAccent? = nil) {
        stop()

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let generation = playbackGeneration
        let resolvedAccent = accent ?? Defaults[.ttsAccent]
        currentText = text
        currentAccent = resolvedAccent
        playbackState = .loading

        speakTask = Task { [weak self] in
            guard let self else { return }
            let provider = registry.activeProvider

            do {
                try await performSpeak(
                    provider,
                    text: text,
                    language: language,
                    accent: resolvedAccent,
                    generation: generation
                )
            } catch is CancellationError {
                self.finishIfCurrent(generation: generation)
                return
            } catch {
                guard !Task.isCancelled, self.playbackGeneration == generation else { return }

                // Fallback to Apple TTS if the current provider isn't Apple
                if provider.id != AppleTTSProvider.providerID,
                   let apple = registry.provider(withID: AppleTTSProvider.providerID)
                {
                    provider.stop()
                    print("[TTS] \(provider.displayName) failed: \(error.localizedDescription), falling back to Apple TTS")
                    do {
                        try await performSpeak(
                            apple,
                            text: text,
                            language: language,
                            accent: resolvedAccent,
                            generation: generation
                        )
                    } catch is CancellationError {
                        self.finishIfCurrent(generation: generation)
                        return
                    } catch {
                        if !Task.isCancelled, self.playbackGeneration == generation {
                            self.finishIfCurrent(generation: generation, error: error.localizedDescription)
                        }
                        return
                    }
                } else {
                    self.finishIfCurrent(generation: generation, error: error.localizedDescription)
                    return
                }
            }

            self.finishIfCurrent(generation: generation)
        }
    }

    /// Reserved entry point for dictionary-mode single English word auto-pronunciation.
    ///
    /// - Yields to `ttsAutoPlaySource` when enabled to avoid double playback.
    /// - Skips restored sessions and deduplicates within the same `translationGeneration`.
    /// - Returns `true` when playback is triggered so `PopupView` can mark
    ///   `autoPlayedGeneration = generation` and avoid `ttsAutoPlayTarget` interrupting it.
    @discardableResult
    func autoPlayWordIfEligible(
        _ text: String,
        language: String,
        isDictionaryWord: Bool,
        generation: Int,
        isRestoredSession: Bool = false
    ) -> Bool {
        guard !isRestoredSession else { return false }
        guard !Defaults[.ttsAutoPlaySource] else { return false }
        guard Defaults[.ttsAutoPlayWordAudio] else { return false }
        guard isDictionaryWord else { return false }
        guard YoudaoAudioTTSProvider.supports(language: language) else { return false }
        guard lastAutoPlayedWordGeneration != generation else { return false }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        lastAutoPlayedWordGeneration = generation
        speak(trimmed, language: language)
        return true
    }

    func stop() {
        playbackGeneration &+= 1
        speakTask?.cancel()
        speakTask = nil
        activePlaybackProvider?.stop()
        activePlaybackProvider = nil
        currentText = nil
        currentAccent = nil
        playbackState = .idle
    }

    var isPlaying: Bool {
        if case .playing = playbackState { return true }
        if case .loading = playbackState { return true }
        return false
    }

    func isPlaying(_ text: String) -> Bool {
        isPlaying && currentText == text
    }

    func isPlaying(_ text: String, accent: TTSAccent) -> Bool {
        isPlaying(text) && currentAccent == accent
    }

    private func performSpeak(
        _ provider: any TTSProvider,
        text: String,
        language: String,
        accent: TTSAccent,
        generation: UInt64
    ) async throws {
        guard !Task.isCancelled, playbackGeneration == generation else {
            throw CancellationError()
        }
        activePlaybackProvider = provider
        playbackState = .playing(providerID: provider.id)
        let rate = effectiveRate(for: language)
        try await provider.speak(text, language: language, accent: accent, rate: rate)
    }

    private func finishIfCurrent(generation: UInt64, error: String? = nil) {
        guard playbackGeneration == generation else { return }
        speakTask = nil
        activePlaybackProvider = nil
        currentText = nil
        currentAccent = nil
        if let error {
            playbackState = .error(error)
        } else {
            playbackState = .idle
        }
    }

    private func effectiveRate(for language: String) -> Float {
        if let override = Defaults[.ttsLanguageRates][language] {
            return Float(override)
        }
        return Float(Defaults[.ttsSpeechRate])
    }
}
