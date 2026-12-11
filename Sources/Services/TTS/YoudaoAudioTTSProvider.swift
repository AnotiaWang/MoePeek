import AVFoundation
import Foundation
import SwiftUI

// MARK: - Audio Stream Player Abstraction

/// Minimal `@MainActor` streaming audio player abstraction for testability.
@MainActor
protocol AudioStreamPlayer: AnyObject {
    func play(url: URL, rate: Float) async throws
    func stop()
}

// MARK: - Youdao Audio TTS Provider

/// Online human English pronunciation provider backed by Youdao Dictionary's free `dictvoice` endpoint.
///
/// Unsupported languages, texts longer than `maxTextLength`, network errors, timeouts, and playback
/// failures throw typed `TTSError` values so `TTSCoordinator` seamlessly falls back to `AppleTTSProvider`.
@MainActor
final class YoudaoAudioTTSProvider: TTSProvider {
    nonisolated static let providerID = "youdao"
    nonisolated static let maxTextLength = 600
    nonisolated static let rateRange: ClosedRange<Float> = 0.5 ... 2.0

    nonisolated let id = providerID
    nonisolated let displayName = "Youdao Dictionary"
    nonisolated let iconSystemName = "waveform"
    nonisolated let isAvailable = true
    var isConfigured: Bool { true }

    /// Strict RFC 3986 unreserved characters so `+`, `&`, `=`, `#`, `?`, `%`, etc. are always percent-encoded.
    private nonisolated static let rfc3986Unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    private let player: any AudioStreamPlayer

    init(player: (any AudioStreamPlayer)? = nil) {
        self.player = player ?? AVAudioStreamPlayer()
    }

    // MARK: - Language & URL Helpers

    nonisolated static func normalizedLanguageCode(_ language: String) -> String {
        let trimmed = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let primary = trimmed.split(whereSeparator: { $0 == "-" || $0 == "_" }).first
        return primary.map(String.init) ?? ""
    }

    nonisolated static func supports(language: String) -> Bool {
        normalizedLanguageCode(language) == "en"
    }

    nonisolated static func percentEncodeQueryValue(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: rfc3986Unreserved) ?? value
    }

    nonisolated static func buildAudioURL(
        text: String,
        language: String,
        accent: TTSAccent
    ) throws -> URL {
        guard supports(language: language) else {
            throw TTSError.unsupportedLanguage(language)
        }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TTSError.playbackFailed("Empty text")
        }
        guard trimmed.count <= maxTextLength else {
            throw TTSError.textTooLong(maxLength: maxTextLength)
        }

        let encodedAudio = percentEncodeQueryValue(trimmed)
        let accentType = accent == .british ? 1 : 2

        var components = URLComponents()
        components.scheme = "https"
        components.host = "dict.youdao.com"
        components.path = "/dictvoice"
        components.percentEncodedQuery = "audio=\(encodedAudio)&le=en&type=\(accentType)"

        guard let url = components.url else {
            throw TTSError.playbackFailed("Failed to construct Youdao audio URL")
        }
        return url
    }

    // MARK: - TTSProvider

    func speak(
        _ text: String,
        language: String,
        accent: TTSAccent,
        rate: Float
    ) async throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let url = try Self.buildAudioURL(text: trimmed, language: language, accent: accent)
        let clampedRate = min(max(rate, Self.rateRange.lowerBound), Self.rateRange.upperBound)
        try await player.play(url: url, rate: clampedRate)
    }

    func stop() {
        player.stop()
    }

    func makeSettingsView() -> AnyView {
        AnyView(
            Label(
                String(localized: "Free online English pronunciation (US/UK). Automatically falls back to Apple TTS for other languages, long text, or offline use."),
                systemImage: "checkmark.circle.fill"
            )
            .foregroundStyle(.green)
        )
    }
}

// MARK: - AVPlayer Streaming Implementation

/// `AVPlayer`-based streaming audio player with deterministic observer/timer cleanup and race protection.
@MainActor
final class AVAudioStreamPlayer: AudioStreamPlayer {
    nonisolated static let defaultStartupTimeout: Duration = .seconds(4)
    nonisolated static let defaultStallTimeout: Duration = .seconds(2)

    private struct ActivePlayback {
        let id: UInt64
        let player: AVPlayer
        let item: AVPlayerItem
        var continuation: CheckedContinuation<Void, Error>?
        var statusObservation: NSKeyValueObservation?
        var timeControlObservation: NSKeyValueObservation?
        var notificationTokens: [NSObjectProtocol]
        var startupTimeoutTask: Task<Void, Never>?
        var stallTimeoutTask: Task<Void, Never>?
        var hasStartedPlaying = false
    }

    private let startupTimeout: Duration
    private let stallTimeout: Duration
    private let autoStartPlayback: Bool
    private var nextSessionID: UInt64 = 0
    nonisolated(unsafe) private var activePlayback: ActivePlayback?

    init(
        startupTimeout: Duration = defaultStartupTimeout,
        stallTimeout: Duration = defaultStallTimeout,
        autoStartPlayback: Bool = true
    ) {
        self.startupTimeout = startupTimeout
        self.stallTimeout = stallTimeout
        self.autoStartPlayback = autoStartPlayback
    }

    deinit {
        if let playback = activePlayback {
            activePlayback = nil
            Self.tearDown(playback, result: .failure(CancellationError()))
        }
    }

    func play(url: URL, rate: Float) async throws {
        try Task.checkCancellation()
        stop()

        nextSessionID &+= 1
        let sessionID = nextSessionID

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                startPlayback(
                    sessionID: sessionID,
                    url: url,
                    rate: rate,
                    continuation: continuation
                )
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelPlayback(sessionID: sessionID)
            }
        }
    }

    func stop() {
        guard let sessionID = activePlayback?.id else { return }
        finishPlayback(sessionID: sessionID, result: .failure(CancellationError()))
    }

    // MARK: - Testing Hooks

    var hasActivePlaybackForTesting: Bool {
        activePlayback != nil
    }

    func handleTimeControlStatusForTesting(_ status: AVPlayer.TimeControlStatus) {
        guard let sessionID = activePlayback?.id else { return }
        handleTimeControlStatus(status, sessionID: sessionID)
    }

    // MARK: - Private Lifecycle

    private func startPlayback(
        sessionID: UInt64,
        url: URL,
        rate: Float,
        continuation: CheckedContinuation<Void, Error>
    ) {
        let item: AVPlayerItem
        let player: AVPlayer
        if autoStartPlayback {
            let urlItem = AVPlayerItem(url: url)
            urlItem.audioTimePitchAlgorithm = .timeDomain
            item = urlItem

            let streamPlayer = AVPlayer(playerItem: urlItem)
            streamPlayer.automaticallyWaitsToMinimizeStalling = true
            streamPlayer.defaultRate = rate
            player = streamPlayer
        } else {
            item = AVPlayerItem(asset: AVMutableComposition())
            player = AVPlayer()
        }

        let center = NotificationCenter.default
        let didEndToken = center.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.finishPlayback(sessionID: sessionID, result: .success(()))
            }
        }

        let failedToEndToken = center.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] notification in
            let message = (notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?
                .localizedDescription ?? "Playback failed before reaching the end"
            MainActor.assumeIsolated {
                self?.finishPlayback(sessionID: sessionID, result: .failure(TTSError.playbackFailed(message)))
            }
        }

        let stalledToken = center.addObserver(
            forName: .AVPlayerItemPlaybackStalled,
            object: item,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scheduleStallTimeout(sessionID: sessionID)
            }
        }

        let statusObservation = Self.observeItemStatus(item) { [weak self] status, errorMessage in
            Task { @MainActor [weak self] in
                self?.handleItemStatus(status, errorMessage: errorMessage, sessionID: sessionID)
            }
        }

        let timeControlObservation = Self.observeTimeControlStatus(player) { [weak self] status in
            Task { @MainActor [weak self] in
                self?.handleTimeControlStatus(status, sessionID: sessionID)
            }
        }

        let startupTimeout = self.startupTimeout
        let startupTimeoutTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: startupTimeout)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.handleStartupTimeout(sessionID: sessionID)
        }

        activePlayback = ActivePlayback(
            id: sessionID,
            player: player,
            item: item,
            continuation: continuation,
            statusObservation: statusObservation,
            timeControlObservation: timeControlObservation,
            notificationTokens: [didEndToken, failedToEndToken, stalledToken],
            startupTimeoutTask: startupTimeoutTask,
            stallTimeoutTask: nil
        )

        if autoStartPlayback {
            player.play()
        }
    }

    private func handleItemStatus(
        _ status: AVPlayerItem.Status,
        errorMessage: String?,
        sessionID: UInt64
    ) {
        guard activePlayback?.id == sessionID else { return }
        if status == .failed {
            let message = errorMessage ?? "Unable to load audio stream"
            finishPlayback(sessionID: sessionID, result: .failure(TTSError.playbackFailed(message)))
        }
    }

    private func handleTimeControlStatus(
        _ status: AVPlayer.TimeControlStatus,
        sessionID: UInt64
    ) {
        guard var playback = activePlayback, playback.id == sessionID else { return }
        switch status {
        case .playing:
            playback.hasStartedPlaying = true
            playback.startupTimeoutTask?.cancel()
            playback.startupTimeoutTask = nil
            playback.stallTimeoutTask?.cancel()
            playback.stallTimeoutTask = nil
            activePlayback = playback
        case .waitingToPlayAtSpecifiedRate:
            if playback.hasStartedPlaying, playback.stallTimeoutTask == nil {
                scheduleStallTimeout(sessionID: sessionID)
            }
        case .paused:
            if playback.hasStartedPlaying {
                finishPlayback(
                    sessionID: sessionID,
                    result: .failure(TTSError.playbackFailed("Audio playback interrupted"))
                )
            }
        @unknown default:
            break
        }
    }

    private func handleStartupTimeout(sessionID: UInt64) {
        guard let playback = activePlayback, playback.id == sessionID, !playback.hasStartedPlaying else {
            return
        }
        finishPlayback(
            sessionID: sessionID,
            result: .failure(TTSError.networkError("Timed out loading audio stream"))
        )
    }

    private func scheduleStallTimeout(sessionID: UInt64) {
        guard var playback = activePlayback, playback.id == sessionID else { return }
        playback.stallTimeoutTask?.cancel()
        let stallTimeout = self.stallTimeout
        playback.stallTimeoutTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: stallTimeout)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            guard let current = self.activePlayback, current.id == sessionID else { return }
            guard current.player.timeControlStatus != .playing else { return }
            self.finishPlayback(
                sessionID: sessionID,
                result: .failure(TTSError.networkError("Audio playback stalled"))
            )
        }
        activePlayback = playback
    }

    private func cancelPlayback(sessionID: UInt64) {
        finishPlayback(sessionID: sessionID, result: .failure(CancellationError()))
    }

    private func finishPlayback(sessionID: UInt64, result: Result<Void, Error>) {
        guard let playback = activePlayback, playback.id == sessionID else { return }
        activePlayback = nil
        Self.tearDown(playback, result: result)
    }

    private nonisolated static func tearDown(_ playback: ActivePlayback, result: Result<Void, Error>) {
        playback.startupTimeoutTask?.cancel()
        playback.stallTimeoutTask?.cancel()
        playback.statusObservation?.invalidate()
        playback.timeControlObservation?.invalidate()
        for token in playback.notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        playback.player.pause()
        playback.player.replaceCurrentItem(with: nil)
        playback.continuation?.resume(with: result)
    }

    // Attach KVO in nonisolated helpers so AVFoundation background callbacks never trip
    // Swift 6 main-actor executor assertions.
    private nonisolated static func observeItemStatus(
        _ item: AVPlayerItem,
        onStatus: @escaping @Sendable (AVPlayerItem.Status, String?) -> Void
    ) -> NSKeyValueObservation {
        item.observe(\.status, options: [.initial, .new]) { observedItem, _ in
            onStatus(observedItem.status, observedItem.error?.localizedDescription)
        }
    }

    private nonisolated static func observeTimeControlStatus(
        _ player: AVPlayer,
        onStatus: @escaping @Sendable (AVPlayer.TimeControlStatus) -> Void
    ) -> NSKeyValueObservation {
        player.observe(\.timeControlStatus, options: [.new]) { observedPlayer, _ in
            onStatus(observedPlayer.timeControlStatus)
        }
    }
}
