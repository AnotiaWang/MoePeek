import Defaults
import Foundation
import SwiftUI

// MARK: - TTS Accent

enum TTSAccent: String, CaseIterable, Defaults.Serializable {
    case american
    case british

    var displayName: String {
        switch self {
        case .american: String(localized: "American English")
        case .british: String(localized: "British English")
        }
    }

    var shortLabel: String {
        switch self {
        case .american: "US"
        case .british: "UK"
        }
    }
}

// MARK: - TTS Provider Protocol

/// Plugin protocol for text-to-speech backends. Each provider is self-contained:
/// owns its playback logic, settings UI, and configuration storage.
protocol TTSProvider: AnyObject, Sendable {
    var id: String { get }
    var displayName: String { get }
    var iconSystemName: String { get }
    var isAvailable: Bool { get }
    @MainActor var isConfigured: Bool { get }

    /// Speak the given text. Provider manages its own playback internally
    /// (AVSpeechSynthesizer for system TTS, AVPlayer for URL-based services).
    /// This method returns when playback finishes or is cancelled.
    @MainActor func speak(
        _ text: String,
        language: String,
        accent: TTSAccent,
        rate: Float
    ) async throws

    /// Stop any in-progress playback immediately.
    @MainActor func stop()

    /// Return a settings view for this provider.
    @MainActor func makeSettingsView() -> AnyView
}

// MARK: - TTS Errors

enum TTSError: LocalizedError, Equatable, Sendable {
    case unsupportedLanguage(String)
    case textTooLong(maxLength: Int)
    case networkError(String)
    case playbackFailed(String)

    var errorDescription: String? {
        switch self {
        case let .unsupportedLanguage(lang):
            return String(localized: "Language not supported for TTS: \(lang)")
        case let .textTooLong(maxLength):
            return String(localized: "Text exceeds the \(maxLength)-character limit for this TTS provider.")
        case let .networkError(message):
            return String(localized: "TTS network error: \(message)")
        case let .playbackFailed(message):
            return String(localized: "TTS playback failed: \(message)")
        }
    }
}

// MARK: - Environment Key

private struct TTSCoordinatorKey: EnvironmentKey {
    static let defaultValue: TTSCoordinator? = nil
}

extension EnvironmentValues {
    var ttsCoordinator: TTSCoordinator? {
        get { self[TTSCoordinatorKey.self] }
        set { self[TTSCoordinatorKey.self] = newValue }
    }
}
