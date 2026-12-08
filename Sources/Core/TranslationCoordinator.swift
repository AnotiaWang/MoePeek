import AppKit
import Defaults

/// Central coordinator that orchestrates: text grabbing → language detection → multi-provider translation.
@MainActor
@Observable
final class TranslationCoordinator {
    /// Tells an action entry point whether it should present a new popup.
    enum ActionOutcome: Sendable, Equatable {
        case present
        case preserve

        var shouldPresent: Bool {
            self == .present
        }
    }

    /// Outcome of a smart translation invocation.
    enum SmartTranslationOutcome: Sendable, Equatable {
        case selection(RichSourceDocument)
        case clipboard(RichSourceDocument)
        case restoredLastResult
        case manualInput
        case cancelled
    }

    private struct LastTranslationSession {
        let sourceText: String
        let detectedLanguage: String?
        let targetLanguage: String
        let detectionResult: DetectionResult?
        let activeSlots: [any TranslationProvider]
        let providerStates: [String: ProviderState]
        let providerReasoning: [String: ProviderReasoning]
    }

    /// Overall translation phase.
    enum Phase: Sendable {
        case idle
        case active
    }

    /// Per-provider translation state.
    enum ProviderState: Sendable, Equatable {
        case awaitingUser
        case waiting
        case translating
        case streaming(partial: String)
        case completed(text: String)
        case truncated(partial: String)
        case error(message: String)
    }

    struct ProviderReasoning: Equatable {
        let startedAt = Date()
        var duration: TimeInterval?
        var text = ""
    }

    private(set) var phase: Phase = .idle
    private(set) var sourceText: String = ""
    /// Images captured with rich source text, keyed by placeholder id. Released with the request.
    private(set) var sourceAttachments: [String: SourceImageAttachment] = [:]
    private(set) var detectedLanguage: String?
    private(set) var targetLanguage: String = ""
    private(set) var providerStates: [String: ProviderState] = [:]
    private(set) var providerReasoning: [String: ProviderReasoning] = [:]
    /// Setting a non-nil error also auto-unpins, so an error never appears in a frozen pinned panel.
    private(set) var globalError: String? {
        didSet {
            if globalError != nil { isPinned = false }
        }
    }
    private(set) var detectionResult: DetectionResult?
    /// Snapshot of expanded provider slots for the current translation session.
    /// PopupView reads this instead of `registry.enabledSlots` to avoid recomputation during streaming.
    private(set) var activeSlots: [any TranslationProvider] = []
    /// Monotonically increasing counter; increments each time `translate()` is called.
    /// Used by PopupView to reset `expandedProviders` for subsequent translations.
    private(set) var translationGeneration: Int = 0
    private(set) var copiedProviderID: String?
    private(set) var copyFeedbackGeneration: Int = 0
    /// Whether the currently displayed active session was restored from the previous closed session.
    private(set) var isRestoredSession: Bool = false
    /// Single source of truth for popup pin state. PopupView toggles, PopupPanelController reads.
    var isPinned: Bool = false

    let registry: TranslationProviderRegistry
    private let permissionManager: any PermissionChecking
    private let grabSelection: @MainActor () async -> RichSourceDocument?
    private let captureOCR: @MainActor () async throws -> String
    private let resolveSmart: @MainActor () async -> SmartTranslationResult
    @ObservationIgnored private let restoresLastResultOnEmptySmart: @MainActor () -> Bool
    private let ocrPasteboard: NSPasteboard
    /// Invalidates capture actions that are still awaiting a result when a newer session starts.
    private var actionToken = 0
    private var activeTasks: [String: Task<Void, Never>] = [:]
    private var copyFeedbackTask: Task<Void, Never>?
    /// In-memory snapshot of the most recent valid translation session (never persisted to disk,
    /// and drops raw `sourceAttachments` bytes to keep long-running memory bounded).
    @ObservationIgnored private var lastSession: LastTranslationSession?

    init(
        permissionManager: any PermissionChecking,
        registry: TranslationProviderRegistry,
        grabSelection: @escaping @MainActor () async -> RichSourceDocument? = TextSelectionManager.grabSelectedDocument,
        captureOCR: @escaping @MainActor () async throws -> String = ScreenCaptureOCR.captureAndRecognize,
        resolveSmart: @escaping @MainActor () async -> SmartTranslationResult = {
            await SmartTranslationResolver.resolve(usesClipboardFallback: Defaults[.smartTranslationUsesClipboardFallback])
        },
        restoresLastResultOnEmptySmart: @escaping @MainActor () -> Bool = {
            Defaults[.smartTranslationRestoresLastResult]
        },
        ocrPasteboard: NSPasteboard = .general
    ) {
        self.permissionManager = permissionManager
        self.registry = registry
        self.grabSelection = grabSelection
        self.captureOCR = captureOCR
        self.resolveSmart = resolveSmart
        self.restoresLastResultOnEmptySmart = restoresLastResultOnEmptySmart
        self.ocrPasteboard = ocrPasteboard
    }

    // MARK: - Public Actions

    /// Triggered by the smart shortcut: selected content → optional invocation-time clipboard →
    /// optional restored last translation → manual input.
    /// Selection capture intentionally runs without an Accessibility permission gate so the
    /// clipboard, last-result, and manual-input fallbacks remain available when that permission is missing.
    @discardableResult
    func translateSmart() async -> SmartTranslationOutcome {
        let requestToken = beginAction()
        let result = await resolveSmart()
        guard !Task.isCancelled, requestToken == actionToken else { return .cancelled }

        switch result {
        case let .selection(document):
            translate(document: document)
            return .selection(document)
        case let .clipboard(document):
            translate(document: document)
            return .clipboard(document)
        case .manualInput:
            if restoreLastSessionIfAvailable() {
                return .restoredLastResult
            }
            prepareInputMode()
            return .manualInput
        case .cancelled:
            return .cancelled
        }
    }

    /// Triggered by keyboard shortcut: grab selected text → translate.
    @discardableResult
    func translateSelection() async -> ActionOutcome {
        let requestToken = beginAction()
        guard permissionManager.isAccessibilityGranted else {
            isRestoredSession = false
            phase = .active
            sourceText = ""
            globalError = String(localized: "Accessibility permission not granted. Open System Settings… to enable it.")
            return .present
        }

        guard let document = await grabSelection(),
              !document.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !Task.isCancelled,
              requestToken == actionToken
        else {
            return .preserve
        }

        translate(document: document)
        return .present
    }

    /// Triggered by the floating icon, which already holds the plain selection. With rich
    /// capture on, re-copy the still-active selection to pick up formatting and images.
    func translateTriggeredSelection(_ text: String) async {
        if TextSelectionManager.isRichCaptureEnabled,
           let document = await ClipboardGrabber.grabRichViaClipboard() {
            translate(document: document)
        } else {
            translate(text)
        }
    }

    /// Triggered by OCR shortcut: screen capture → OCR → translate.
    @discardableResult
    func ocrAndTranslate() async -> ActionOutcome {
        let requestToken = beginAction()
        guard permissionManager.isScreenRecordingGranted else {
            isRestoredSession = false
            phase = .active
            sourceText = ""
            globalError = String(localized: "Screen recording permission not granted. Open System Settings… to enable it.")
            return .present
        }

        do {
            let text = try await captureOCR()
            guard !Task.isCancelled, requestToken == actionToken else {
                return .preserve
            }
            translate(text)
            return .present
        } catch OCRError.captureCancelled {
            return .preserve
        } catch is CancellationError {
            return .preserve
        } catch {
            guard requestToken == actionToken else { return .preserve }
            phase = .active
            sourceText = ""
            globalError = String(localized: "OCR failed: \(error.localizedDescription)")
            return .present
        }
    }

    /// How a silent-OCR attempt ended: toast on success, panel on failure, nothing on cancel.
    enum SilentOCROutcome: Sendable, Equatable {
        case copied
        case cancelled
        case failed
    }

    /// Triggered by the silent-OCR shortcut: screen capture → OCR → clipboard. No popup.
    /// Success stays silent apart from the caller's toast; failures surface the panel with
    /// the error so a dead-looking shortcut is never left unexplained.
    @discardableResult
    func ocrToClipboard() async -> SilentOCROutcome {
        let requestToken = beginAction()
        guard permissionManager.isScreenRecordingGranted else {
            isRestoredSession = false
            phase = .active
            sourceText = ""
            globalError = String(localized: "Screen recording permission not granted. Open System Settings… to enable it.")
            return .failed
        }

        do {
            let text = try await captureOCR()
            guard !Task.isCancelled, requestToken == actionToken else {
                return .cancelled
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return .cancelled }
            return await ClipboardGrabber.withStableAccess(to: ocrPasteboard) { pasteboard -> SilentOCROutcome? in
                // A pending restoration may finish after this action is cancelled or superseded.
                guard !Task.isCancelled, requestToken == self.actionToken else { return .cancelled }
                pasteboard.clearContents()
                guard pasteboard.setString(trimmed, forType: .string) else { return .cancelled }
                return .copied
            } ?? .cancelled
        } catch OCRError.captureCancelled {
            return .cancelled
        } catch is CancellationError {
            return .cancelled
        } catch {
            guard requestToken == actionToken else { return .cancelled }
            phase = .active
            sourceText = ""
            globalError = String(localized: "OCR failed: \(error.localizedDescription)")
            return .failed
        }
    }

    /// Read clipboard text and translate directly.
    func translateClipboard() async {
        if Defaults[.captureRichText],
           let payload = RichTextImporter.payload(from: NSPasteboard.general),
           let document = await RichTextImporter.document(from: payload) {
            translate(document: document)
            return
        }
        guard let text = NSPasteboard.general.string(forType: .string),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            phase = .active
            sourceText = ""
            globalError = String(localized: "Clipboard is empty. Copy some text first.")
            return
        }
        translate(text)
    }

    /// Reset state and enter input mode (empty source input for manual typing).
    func prepareInputMode() {
        invalidatePendingAction()
        cancelAll()
        clearCopyFeedback()
        isRestoredSession = false
        globalError = nil
        sourceText = ""
        sourceAttachments = [:]
        detectedLanguage = nil
        targetLanguage = SupportedLanguages.resolvedTarget(
            Defaults[.targetLanguage],
            favoriteCodes: Defaults[.favoriteTargetLanguages]
        )
        providerStates = [:]
        detectionResult = nil
        activeSlots = []
        phase = .active
    }

    /// Translate text with all enabled providers in parallel.
    /// Launches provider tasks in the background and returns immediately.
    /// Attachments from the current session survive as long as the text still references them.
    func translate(_ text: String) {
        startTranslation(
            text,
            attachments: SourceAttachmentReference.retainedAttachments(sourceAttachments, referencedIn: text)
        )
    }

    func translate(document: RichSourceDocument) {
        startTranslation(document.markdown, attachments: document.attachments)
    }

    private func startTranslation(_ text: String, attachments: [String: SourceImageAttachment]) {
        invalidatePendingAction()
        isRestoredSession = false
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            phase = .active
            sourceText = ""
            globalError = String(localized: "Empty text")
            return
        }

        cancelAll()
        clearCopyFeedback()
        globalError = nil

        sourceText = trimmed
        sourceAttachments = attachments

        // Language detection: check sourceLanguage setting
        let forcedSource = Defaults[.sourceLanguage]

        if forcedSource != "auto" {
            // User specified a source language in the panel or settings
            detectedLanguage = forcedSource
            detectionResult = nil
        } else {
            // Auto-detect with configurable threshold and hints
            let threshold = Defaults[.detectionConfidenceThreshold]
            let hints = buildLanguageHints()
            let result = LanguageDetector.detectWithConfidence(
                trimmed, threshold: threshold, preferredSourceHints: hints
            )
            detectionResult = result
            detectedLanguage = result.language
        }

        targetLanguage = resolveTargetLanguage(detected: detectedLanguage)
        phase = .active

        let providers = registry.enabledSlots
        activeSlots = providers
        translationGeneration += 1
        guard !providers.isEmpty else {
            globalError = String(localized: "No providers enabled. Enable at least one in Settings.")
            return
        }

        // Initialize every enabled slot, but only launch providers configured for automatic translation.
        providerStates = [:]
        for provider in providers {
            providerStates[provider.id] = registry.translatesAutomatically(provider) ? .waiting : .awaitingUser
        }

        for provider in providers where registry.translatesAutomatically(provider) {
            launchProvider(provider, text: trimmed, from: detectedLanguage, to: targetLanguage)
        }
    }

    /// Start an enabled provider that was left idle for on-demand translation.
    func translateProvider(_ provider: any TranslationProvider) {
        guard phase == .active,
              !sourceText.isEmpty,
              activeSlots.contains(where: { $0.id == provider.id }),
              providerStates[provider.id] == .awaitingUser
        else { return }

        isRestoredSession = false
        providerStates[provider.id] = .waiting
        launchProvider(provider, text: sourceText, from: detectedLanguage, to: targetLanguage)
    }

    /// Retry a single provider that previously errored.
    func retryProvider(_ provider: any TranslationProvider) {
        guard phase == .active,
              !sourceText.isEmpty,
              providerStates[provider.id]?.isError == true
        else { return }
        isRestoredSession = false
        activeTasks[provider.id]?.cancel()
        providerStates[provider.id] = .waiting
        launchProvider(provider, text: sourceText, from: detectedLanguage, to: targetLanguage)
    }

    @discardableResult
    func copyResult(atDisplayIndex index: Int) -> Bool {
        guard activeSlots.indices.contains(index) else { return false }
        return copyResult(forProviderID: activeSlots[index].id)
    }

    @discardableResult
    func copyResult(forProviderID providerID: String) -> Bool {
        guard let rawText = providerStates[providerID]?.copyableText else { return false }
        let resultText = MarkdownSupport.removingAttachmentPlaceholders(rawText)
        guard !resultText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }

        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(resultText, forType: .string) else { return false }
        showCopyFeedback(forProviderID: providerID)
        return true
    }

    func dismiss() {
        if restoresLastResultOnEmptySmart() {
            if let snapshot = snapshotCurrentSession() {
                lastSession = snapshot
            }
        } else {
            lastSession = nil
        }

        invalidatePendingAction()
        cancelAll()
        clearCopyFeedback()
        isRestoredSession = false
        phase = .idle
        sourceText = ""
        sourceAttachments = [:]
        detectedLanguage = nil
        targetLanguage = ""
        providerStates = [:]
        globalError = nil
        detectionResult = nil
        activeSlots = []
        isPinned = false
    }

    // MARK: - Computed Helpers

    /// Whether any provider has completed with a result.
    var hasAnyResult: Bool {
        providerStates.values.contains { state in
            if case .completed = state { return true }
            return false
        }
    }

    /// Whether no provider has active translation work, including untouched on-demand providers.
    var allFinished: Bool {
        guard !providerStates.isEmpty else { return true }
        return providerStates.values.allSatisfy { state in
            switch state {
            case .awaitingUser, .completed, .truncated, .error: return true
            default: return false
            }
        }
    }

    // MARK: - Private

    private func beginAction() -> Int {
        actionToken &+= 1
        return actionToken
    }

    private func invalidatePendingAction() {
        actionToken &+= 1
    }

    private var hasActiveTranslationSession: Bool {
        guard case .active = phase,
              globalError == nil,
              !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !activeSlots.isEmpty
        else { return false }
        return true
    }

    /// Captures a normalized in-memory snapshot of the current session before `dismiss()` cancels
    /// active tasks. In-flight states are converted to `.awaitingUser` so restored cards never spin
    /// indefinitely, unfinished reasoning is dropped, and `sourceAttachments` bytes are not retained.
    private func snapshotCurrentSession() -> LastTranslationSession? {
        guard hasActiveTranslationSession else { return nil }

        var normalizedStates: [String: ProviderState] = [:]
        var normalizedReasoning: [String: ProviderReasoning] = [:]

        for slot in activeSlots {
            let state = providerStates[slot.id] ?? .awaitingUser
            let frozenState: ProviderState = switch state {
            case .completed, .truncated, .error, .awaitingUser:
                state
            case .waiting, .translating, .streaming:
                .awaitingUser
            }
            normalizedStates[slot.id] = frozenState

            switch frozenState {
            case .completed, .truncated:
                if let reasoning = providerReasoning[slot.id], reasoning.duration != nil {
                    normalizedReasoning[slot.id] = reasoning
                }
            default:
                break
            }
        }

        return LastTranslationSession(
            sourceText: sourceText,
            detectedLanguage: detectedLanguage,
            targetLanguage: targetLanguage,
            detectionResult: detectionResult,
            activeSlots: activeSlots,
            providerStates: normalizedStates,
            providerReasoning: normalizedReasoning
        )
    }

    private func restoreLastSessionIfAvailable() -> Bool {
        guard restoresLastResultOnEmptySmart() else {
            lastSession = nil
            return false
        }

        if hasActiveTranslationSession {
            return true
        }

        guard let session = lastSession else { return false }

        let validSlots = session.activeSlots.filter { slot in
            registry.provider(withID: slot.configurationID) != nil
        }
        guard !validSlots.isEmpty else {
            lastSession = nil
            return false
        }

        let validIDs = Set(validSlots.map(\.id))
        let filteredStates = session.providerStates.filter { validIDs.contains($0.key) }
        let filteredReasoning = session.providerReasoning.filter { validIDs.contains($0.key) }

        invalidatePendingAction()
        cancelAll()
        clearCopyFeedback()
        globalError = nil
        sourceText = session.sourceText
        sourceAttachments = [:]
        detectedLanguage = session.detectedLanguage
        targetLanguage = session.targetLanguage
        detectionResult = session.detectionResult
        activeSlots = validSlots
        providerStates = filteredStates
        providerReasoning = filteredReasoning
        translationGeneration += 1
        isRestoredSession = true
        phase = .active
        return true
    }

    /// Markdown sources go to LLM providers verbatim with a preserve-formatting instruction;
    /// machine translation APIs get plain text because they cannot honor either.
    private func launchProvider(
        _ provider: any TranslationProvider,
        text: String,
        from sourceLang: String?,
        to targetLang: String
    ) {
        let isMarkdown = MarkdownSupport.looksLikeMarkdown(text)
        let sendsMarkdown = isMarkdown && provider.acceptsMarkdownInput
        let providerText = (isMarkdown && !provider.acceptsMarkdownInput) ? MarkdownSupport.plainText(from: text) : text
        guard !providerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            providerStates[provider.id] = .error(message: String(localized: "Nothing to translate after removing images."))
            return
        }
        let generation = translationGeneration
        let task = Task {
            await TranslationRequestContext.$sourceIsMarkdown.withValue(sendsMarkdown) {
                await runProvider(
                    provider,
                    text: providerText,
                    from: sourceLang,
                    to: targetLang,
                    generation: generation
                )
            }
        }
        activeTasks[provider.id] = task
    }

    private func runProvider(
        _ provider: any TranslationProvider,
        text: String,
        from sourceLang: String?,
        to targetLang: String,
        generation: Int
    ) async {
        defer {
            // Only clean up if not cancelled: when retryProvider() replaces a task,
            // the cancelled old task must not remove the new task's dictionary entry.
            if !Task.isCancelled {
                activeTasks.removeValue(forKey: provider.id)
            }
        }
        guard !Task.isCancelled, generation == translationGeneration else { return }
        providerStates[provider.id] = .translating
        if provider.supportsReasoning, Defaults[.reasoningDisplay] != .off {
            providerReasoning[provider.id] = ProviderReasoning()
        }

        var accumulated = ""
        do {
            for try await event in provider.translateStream(text, from: sourceLang, to: targetLang) {
                guard !Task.isCancelled, generation == translationGeneration else { return }
                switch event {
                case let .reasoning(text):
                    providerReasoning[provider.id]?.text += text
                case let .content(text):
                    guard !text.isEmpty else { continue }
                    if let startedAt = providerReasoning[provider.id]?.startedAt,
                       providerReasoning[provider.id]?.duration == nil {
                        providerReasoning[provider.id]?.duration = max(0, Date().timeIntervalSince(startedAt))
                    }
                    accumulated += text
                    providerStates[provider.id] = .streaming(partial: accumulated)
                }
            }

            guard !Task.isCancelled, generation == translationGeneration else { return }

            if accumulated.isEmpty {
                providerReasoning.removeValue(forKey: provider.id)
                providerStates[provider.id] = .error(message: String(localized: "Translation returned empty result"))
            } else {
                providerStates[provider.id] = .completed(text: accumulated)
            }
        } catch TranslationError.outputTokenLimitReached where !accumulated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard !Task.isCancelled, generation == translationGeneration else { return }
            providerStates[provider.id] = .truncated(partial: accumulated)
        } catch {
            guard !Task.isCancelled, generation == translationGeneration else { return }
            providerReasoning.removeValue(forKey: provider.id)
            providerStates[provider.id] = .error(message: error.localizedDescription)
        }
    }

    private func cancelAll() {
        for (_, task) in activeTasks {
            task.cancel()
        }
        activeTasks.removeAll()
        providerReasoning.removeAll()
    }

    private func showCopyFeedback(forProviderID providerID: String) {
        copyFeedbackTask?.cancel()
        copiedProviderID = providerID
        copyFeedbackGeneration += 1

        copyFeedbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            guard self?.copiedProviderID == providerID else { return }
            self?.copiedProviderID = nil
            self?.copyFeedbackTask = nil
        }
    }

    private func clearCopyFeedback() {
        copyFeedbackTask?.cancel()
        copyFeedbackTask = nil
        copiedProviderID = nil
    }

    /// Build language hints (BCP 47 codes) based on user's target/source language preferences.
    /// Likely source languages are inferred from the target language for common translation pairs.
    private func buildLanguageHints() -> [String: Double]? {
        let target = SupportedLanguages.resolvedTarget(
            Defaults[.targetLanguage],
            favoriteCodes: Defaults[.favoriteTargetLanguages]
        )
        let source = Defaults[.sourceLanguage]

        var hints: [String: Double] = [:]

        // If user specified a preferred source language, give it a boost
        if source != "auto" {
            hints[source] = 0.5
        }

        // Infer likely source languages from target language
        switch target {
        case let t where t.hasPrefix("zh"):
            hints["en", default: 0] += 0.2
            hints["ja", default: 0] += 0.1
            hints["ko", default: 0] += 0.05
        case "en":
            hints["zh-Hans", default: 0] += 0.2
            hints["ja", default: 0] += 0.1
            hints["ko", default: 0] += 0.05
            hints["fr", default: 0] += 0.05
            hints["de", default: 0] += 0.05
            hints["es", default: 0] += 0.05
        case "ja":
            hints["en", default: 0] += 0.2
            hints["zh-Hans", default: 0] += 0.1
        case "ko":
            hints["en", default: 0] += 0.2
            hints["zh-Hans", default: 0] += 0.1
            hints["ja", default: 0] += 0.05
        case "fr", "de", "es", "it", "pt-BR", "pl", "nl", "tr", "uk", "id", "sv":
            hints["en", default: 0] += 0.2
            hints["fr", default: 0] += 0.05
            hints["de", default: 0] += 0.05
            hints["es", default: 0] += 0.05
            hints["it", default: 0] += 0.05
            hints["pt-BR", default: 0] += 0.05
        case "ru":
            hints["en", default: 0] += 0.2
        case "ar":
            hints["en", default: 0] += 0.2
        default:
            break
        }

        // Don't hint the target language itself as a source
        hints.removeValue(forKey: target)

        return hints.isEmpty ? nil : hints
    }

    private func resolveTargetLanguage(detected: String?) -> String {
        SupportedLanguages.resolvedTarget(
            Defaults[.targetLanguage],
            detectedLanguage: detected,
            favoriteCodes: Defaults[.favoriteTargetLanguages]
        )
    }
}

extension TranslationCoordinator.ProviderState {
    var copyableText: String? {
        switch self {
        case let .streaming(partial), let .truncated(partial):
            partial
        case let .completed(text):
            text
        case .awaitingUser, .waiting, .translating, .error:
            nil
        }
    }

    fileprivate var isError: Bool {
        switch self {
        case .error, .truncated: true
        default: false
        }
    }
}
