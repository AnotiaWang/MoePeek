import AppKit
import Defaults
import Foundation
import KeyboardShortcuts

// MARK: - Supported Languages

/// Languages available throughout the app. Individual providers can support a subset.
enum SupportedLanguages {
    /// The target list shown before customizable favorites were introduced.
    /// Keep this order stable so existing users see the same choices by default.
    static let defaultTargetCodes: [String] = [
        "en", "zh-Hans", "zh-Hant", "ja", "ko",
        "fr", "de", "es", "pt-BR", "ru", "ar", "it", "th", "vi",
    ]

    /// Complete catalog used by source selection and language detection.
    static let codes: [String] = defaultTargetCodes + [
        "pl", "nl", "tr", "uk", "id", "sv",
    ]

    /// All supported language codes and their localized display names.
    static var all: [(code: String, name: String)] {
        codes.map { code in
            (code: code, name: Locale.current.localizedString(forIdentifier: code) ?? code)
        }
    }

    /// Set of all supported language codes.
    static let codeSet: Set<String> = Set(codes)

    /// English full names for language codes, used when interpolating into LLM prompts.
    ///
    /// Small models (≤2B params) often fail to recognize BCP-47 codes like `zh-Hans`,
    /// so we expand to a stable English name. We hardcode the mapping rather than
    /// using `Locale.localizedString(forIdentifier:)` to avoid locale-dependent
    /// variations like "Chinese, Simplified" vs "Simplified Chinese".
    private static let englishNames: [String: String] = [
        "en": "English",
        "zh-Hans": "Simplified Chinese",
        "zh-Hant": "Traditional Chinese",
        "ja": "Japanese",
        "ko": "Korean",
        "fr": "French",
        "de": "German",
        "es": "Spanish",
        "pt-BR": "Brazilian Portuguese",
        "ru": "Russian",
        "ar": "Arabic",
        "it": "Italian",
        "th": "Thai",
        "vi": "Vietnamese",
        "pl": "Polish",
        "nl": "Dutch",
        "tr": "Turkish",
        "uk": "Ukrainian",
        "id": "Indonesian",
        "sv": "Swedish",
    ]

    /// Returns the English full name for a language code (e.g. `zh-Hans` → `Simplified Chinese`).
    /// Falls back to the code itself for unknown identifiers.
    static func englishName(for code: String) -> String {
        englishNames[code] ?? code
    }

}

// MARK: - App Language

enum AppLanguage: String, CaseIterable, Defaults.Serializable {
    case system = ""
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    var displayName: String {
        switch self {
        case .system: String(localized: "System Default")
        case .english: "English"
        case .simplifiedChinese: "简体中文"
        }
    }
}

// MARK: - Text Detection Mode

enum TextDetectionMode: String, CaseIterable, Defaults.Serializable {
    case conservative  // Tier 1 only (AX API)
    case standard      // Tier 1 + Tier 2 (AX + AppleScript)
    case full          // Tier 1 + Tier 2 + Tier 3 (AX + AppleScript + ⌘C simulation)
}

// MARK: - Result View Mode

enum ReasoningDisplay: String, Defaults.Serializable {
    case off, status, livePreview
}

enum ResultViewMode: String, Defaults.Serializable {
    case rendered
    case source
    case rich
}

enum SourceViewMode: String, Defaults.Serializable {
    case editor
    case rich
}

// MARK: - Menu Bar Icon Style

enum MenuBarIconStyle: String, CaseIterable, Defaults.Serializable {
    case filled
    case custom
}

enum MenuBarCustomIconSource: String, CaseIterable, Defaults.Serializable {
    case symbol
    case image
}

/// Constants describing the SF Symbols catalog used by the menu bar icon UI.
enum MenuBarIconCatalog {
    /// Default SF Symbol surfaced when the user first picks a custom symbol icon.
    /// Kept in sync with the `filled` style so switching to custom is non-disruptive.
    static let defaultSymbol = "character.bubble.fill"

    /// Curated SF Symbol presets exposed in Settings. Names must exist on macOS 14.
    static let presets: [String] = [
        "character.bubble.fill",
        "text.bubble.fill",
        "bubble.left.fill",
        "globe",
        "globe.americas.fill",
        "character.book.closed.fill",
        "text.viewfinder",
        "sparkles",
        "abc",
        "textformat",
        "character",
        "command",
    ]
}

// MARK: - Trigger Icon Activation Mode

enum TriggerActivationMode: String, CaseIterable, Defaults.Serializable {
    case hover  // Hover over the trigger icon (default behavior)
    case click  // Click the trigger icon
}

// MARK: - Settings Tab

enum SettingsTab: String, Defaults.Serializable {
    case general
    case excludedApps
    case services
    case providerOrder
    case audio
    case about
}

// MARK: - Keyboard Shortcuts

extension KeyboardShortcuts.Name {
    static let smartTranslation = Self("smartTranslation")
    static let translateSelection = Self("translateSelection", initial: .init(.d, modifiers: .option))
    static let ocrScreenshot = Self("ocrScreenshot", initial: .init(.s, modifiers: .option))
    static let silentOCR = Self("silentOCR")
    static let inputTranslation = Self("inputTranslation", initial: .init(.a, modifiers: .option))
    static let clipboardTranslation = Self("clipboardTranslation", initial: .init(.v, modifiers: .option))
    @MainActor static let swapLanguages: Self = {
        let name = Self("swapLanguages", initial: .init(.t, modifiers: .option))
        // Clear legacy or default bindings that conflict with popup or global actions.
        if let current = KeyboardShortcuts.getShortcut(for: name),
           SwapLanguagesShortcut.isReserved(current) {
            KeyboardShortcuts.setShortcut(nil, for: name)
        }
        KeyboardShortcuts.disable(name)
        return name
    }()

    private static let globalTranslationNames: [Self] = [
        .smartTranslation,
        .translateSelection,
        .ocrScreenshot,
        .silentOCR,
        .inputTranslation,
        .clipboardTranslation,
    ]

    @MainActor
    static func isGlobalTranslationShortcutInUse(
        _ shortcut: KeyboardShortcuts.Shortcut,
        excluding name: Self? = nil,
        shortcutForName: @MainActor (Self) -> KeyboardShortcuts.Shortcut? = KeyboardShortcuts.getShortcut(for:)
    ) -> Bool {
        globalTranslationNames.contains { $0 != name && shortcutForName($0) == shortcut }
    }
}

/// Keeps the swap shortcut popup-local even though the package recorder uses global names.
@MainActor
enum SwapLanguagesShortcut {
    static let didChangeNotification = Notification.Name("SwapLanguagesShortcutDidChange")

    private static let popupReservedNumberKeys: Set<KeyboardShortcuts.Key> = [
        .one, .two, .three, .four, .five, .six, .seven, .eight, .nine,
        .keypad1, .keypad2, .keypad3, .keypad4, .keypad5,
        .keypad6, .keypad7, .keypad8, .keypad9,
    ]

    /// `PopupPanel.sendEvent` runs before `NSTextView`, so preserve standard editing and navigation.
    private static let textEditingShortcuts: Set<KeyboardShortcuts.Shortcut> = [
        .init(.a, modifiers: .command),
        .init(.b, modifiers: .command),
        .init(.c, modifiers: .command),
        .init(.e, modifiers: .command),
        .init(.f, modifiers: .command),
        .init(.f, modifiers: [.command, .option]),
        .init(.g, modifiers: .command),
        .init(.g, modifiers: [.command, .shift]),
        .init(.j, modifiers: .command),
        .init(.i, modifiers: .command),
        .init(.u, modifiers: .command),
        .init(.v, modifiers: .command),
        .init(.v, modifiers: [.command, .option, .shift]),
        .init(.x, modifiers: .command),
        .init(.z, modifiers: .command),
        .init(.z, modifiers: [.command, .shift]),
        .init(.leftArrow, modifiers: .command),
        .init(.rightArrow, modifiers: .command),
        .init(.upArrow, modifiers: .command),
        .init(.downArrow, modifiers: .command),
        .init(.leftArrow, modifiers: [.command, .shift]),
        .init(.rightArrow, modifiers: [.command, .shift]),
        .init(.upArrow, modifiers: [.command, .shift]),
        .init(.downArrow, modifiers: [.command, .shift]),
        .init(.leftArrow, modifiers: .option),
        .init(.rightArrow, modifiers: .option),
        .init(.leftArrow, modifiers: [.option, .shift]),
        .init(.rightArrow, modifiers: [.option, .shift]),
        .init(.delete, modifiers: .option),
        .init(.deleteForward, modifiers: .option),
        .init(.delete, modifiers: [.option, .shift]),
        .init(.deleteForward, modifiers: [.option, .shift]),
        .init(.delete, modifiers: .command),
        .init(.deleteForward, modifiers: .command),
        .init(.delete, modifiers: [.command, .shift]),
        .init(.deleteForward, modifiers: [.command, .shift]),
    ]

    static var current: KeyboardShortcuts.Shortcut? {
        KeyboardShortcuts.getShortcut(for: .swapLanguages)
    }

    static func recorderDidChange() {
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    static func matches(_ event: NSEvent) -> Bool {
        guard let current, let eventShortcut = KeyboardShortcuts.Shortcut(event: event) else {
            return false
        }
        return eventShortcut == current
    }

    static func isReserved(_ shortcut: KeyboardShortcuts.Shortcut) -> Bool {
        if shortcut.key == .return || shortcut.key == .keypadEnter || shortcut.key == .escape {
            return true
        }

        if shortcut == .init(.comma, modifiers: .command) {
            return true
        }

        if shortcut.modifiers == .command,
           let key = shortcut.key,
           popupReservedNumberKeys.contains(key) {
            return true
        }

        if textEditingShortcuts.contains(shortcut) {
            return true
        }

        return KeyboardShortcuts.Name.isGlobalTranslationShortcutInUse(shortcut)
    }
}

// MARK: - User Defaults Keys

extension Defaults.Keys {
    static let smartTranslationUsesClipboardFallback = Key<Bool>("smartTranslationUsesClipboardFallback", default: true)
    static let smartTranslationRestoresLastResult = Key<Bool>("smartTranslationRestoresLastResult", default: true)

    // Optional HTTP CONNECT proxy for Google Translate.
    static let googleProxyEnabled = Key<Bool>("provider_google_proxyEnabled", default: false)
    static let googleProxyHost = Key<String>("provider_google_proxyHost", default: "127.0.0.1")
    static let googleProxyPort = Key<String>("provider_google_proxyPort", default: "7890")

    static let targetLanguage = Key<String>("targetLanguage", default: "zh-Hans")
    static let favoriteTargetLanguages = Key<[String]>(
        "favoriteTargetLanguages",
        default: SupportedLanguages.defaultTargetCodes
    )
    static let sourceLanguage = Key<String>("sourceLanguage", default: "auto")

    // Enabled translation providers
    static let enabledProviders = Key<Set<String>>("enabledProviders", default: ["openai"])

    // Enabled providers that wait for an explicit action in the result card.
    // Storing the opt-out keeps automatic translation as the backward-compatible default.
    static let onDemandProviderIDs = Key<Set<String>>("onDemandProviderIDs", default: [])

    // User-defined display order for providers (ordered list of provider IDs)
    static let providerOrder = Key<[String]>("providerOrder", default: [])

    // Language detection
    static let detectionConfidenceThreshold = Key<Double>("detectionConfidenceThreshold", default: 0.3)

    // Clipboard grabber timeout
    static let clipboardTimeout = Key<Int>("clipboardTimeout", default: 200)

    // Auto-detect text selection
    static let isAutoDetectEnabled = Key<Bool>("isAutoDetectEnabled", default: true)
    static let textDetectionMode = Key<TextDetectionMode>("textDetectionMode", default: .full)
    static let triggerActivationMode = Key<TriggerActivationMode>("triggerActivationMode", default: .hover)
    static let excludedAppBundleIDs = Key<Set<String>>("excludedAppBundleIDs", default: [])

    // Appearance
    static let showInDock = Key<Bool>("showInDock", default: true)

    // Menu bar icon
    static let menuBarIconStyle = Key<MenuBarIconStyle>("menuBarIconStyle", default: .filled)
    static let menuBarCustomIconSource = Key<MenuBarCustomIconSource>("menuBarCustomIconSource", default: .symbol)
    static let menuBarCustomSymbolName = Key<String>("menuBarCustomSymbolName", default: MenuBarIconCatalog.defaultSymbol)
    static let menuBarCustomIconIsTemplate = Key<Bool>("menuBarCustomIconIsTemplate", default: true)
    // Bumped whenever the custom icon file is replaced so SwiftUI re-evaluates the cached image.
    static let menuBarCustomIconRevision = Key<Int>("menuBarCustomIconRevision", default: 0)

    // Onboarding
    static let hasCompletedOnboarding = Key<Bool>("hasCompletedOnboarding", default: false)

    // Popup panel default size
    static let popupDefaultWidth = Key<Int>("popupDefaultWidth", default: 450)
    static let popupDefaultHeight = Key<Int>("popupDefaultHeight", default: 350)
    static let popupInputHeight = Key<Int>("popupInputHeight", default: 48)
    static let popupFontSize = Key<Int>("popupFontSize", default: 13)
    static let reasoningDisplay = Key<ReasoningDisplay>("reasoningDisplay", default: .status)
    static let popupFontName = Key<String>("popupFontName", default: "")

    // Markdown rendering of translation results
    static let renderMarkdownResults = Key<Bool>("renderMarkdownResults", default: true)
    static let resultViewMode = Key<ResultViewMode>("resultViewMode", default: .rendered)
    static let sourceViewMode = Key<SourceViewMode>("sourceViewMode", default: .editor)

    // Rich text capture (⌘C simulation keeps formatting and images)
    static let captureRichText = Key<Bool>("captureRichText", default: false)

    // Smart query preprocessing & AI query modes (LLM services)
    static let automaticWordSegmentation = Key<Bool>("automaticWordSegmentation", default: true)
    static let removeCodeCommentSymbols = Key<Bool>("removeCodeCommentSymbols", default: true)
    static let replaceNewlineWithSpace = Key<Bool>("replaceNewlineWithSpace", default: false)
    static let enableAIDictionary = Key<Bool>("enableAIDictionary", default: true)
    static let enableAISentence = Key<Bool>("enableAISentence", default: true)

    // Popup panel last dragged position (used when popupRememberPosition is enabled).
    // We persist the top-left corner so the visual position stays anchored even when the
    // panel size differs between sessions (default size can change via Settings sliders or
    // the in-panel resize grip).
    static let popupRememberPosition = Key<Bool>("popupRememberPosition", default: true)
    static let popupHasSavedPosition = Key<Bool>("popupHasSavedPosition", default: false)
    static let popupLastTopLeftX = Key<Double>("popupLastTopLeftX", default: 0)
    static let popupLastTopLeftY = Key<Double>("popupLastTopLeftY", default: 0)

    // Settings tab selection
    static let selectedSettingsTab = Key<SettingsTab>("selectedSettingsTab", default: .general)

    // Custom providers
    static let customProviders = Key<[CustomProviderDefinition]>("customProviders", default: [])

    // App language override
    static let appLanguage = Key<AppLanguage>("appLanguage", default: .system)

    // TTS (Text-to-Speech)
    static let ttsProvider = Key<String>("tts_provider", default: "youdao")
    static let ttsAccent = Key<TTSAccent>("tts_accent", default: .american)
    static let ttsSpeechRate = Key<Double>("tts_speechRate", default: 1.0)
    static let ttsAutoPlaySource = Key<Bool>("tts_autoPlaySource", default: false)
    static let ttsAutoPlayTarget = Key<Bool>("tts_autoPlayTarget", default: false)
    // Reserved for dictionary-mode single English word auto-pronunciation.
    static let ttsAutoPlayWordAudio = Key<Bool>("tts_autoPlayWordAudio", default: false)
    // "first" = first provider to complete; otherwise a specific provider ID
    static let ttsAutoPlayTargetProvider = Key<String>("tts_autoPlayTargetProvider", default: "first")
    static let ttsLanguageRates = Key<[String: Double]>("tts_languageRates", default: [:])
}
