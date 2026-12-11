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

    /// Pure value snapshot of preprocessing and query-routing settings (injectable for isolated tests).
    struct QuerySettings: Sendable, Equatable {
        var preprocessing: TextPreprocessor.Options
        var routing: QueryRoutingConfig

        @MainActor
        static func currentFromDefaults() -> QuerySettings {
            QuerySettings(
                preprocessing: TextPreprocessor.Options(
                    automaticWordSegmentation: Defaults[.automaticWordSegmentation],
                    removeCodeCommentSymbols: Defaults[.removeCodeCommentSymbols],
                    replaceNewlineWithSpace: Defaults[.replaceNewlineWithSpace]
                ),
                routing: QueryRoutingConfig(
                    enableDictionary: Defaults[.enableAIDictionary],
                    enableSentence: Defaults[.enableAISentence]
                )
            )
        }
    }

    private struct LastTranslationSession {
        let sourceText: String
        let detectedLanguage: String?
        let targetLanguage: String
        let detectionResult: DetectionResult?
        let queryRoute: QueryRoute?
        let sourceIsMarkdown: Bool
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
        case stopped(partial: String)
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
    /// Resolved three-state query route for the current active session (read by UI & M7 cards).
    private(set) var currentQueryRoute: QueryRoute?
    /// Whether the current source input was treated as rich/Markdown (bypasses destructive cleanup and forces `.translation`).
    private(set) var sourceIsMarkdown: Bool = false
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
    @ObservationIgnored private let querySettings: @MainActor () -> QuerySettings
    @ObservationIgnored private let streamThrottleInterval: Duration
    private let ocrPasteboard: NSPasteboard
    /// Invalidates capture actions that are still awaiting a result when a newer session starts.
    private var actionToken = 0
    private var activeTasks: [String: Task<Void, Never>] = [:]
    private var activePipelines: [String: StreamTextPipeline] = [:]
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
        querySettings: @escaping @MainActor () -> QuerySettings = QuerySettings.currentFromDefaults,
        streamThrottleInterval: Duration = .milliseconds(200),
        ocrPasteboard: NSPasteboard = .general
    ) {
        self.permissionManager = permissionManager
        self.registry = registry
        self.grabSelection = grabSelection
        self.captureOCR = captureOCR
        self.resolveSmart = resolveSmart
        self.restoresLastResultOnEmptySmart = restoresLastResultOnEmptySmart
        self.querySettings = querySettings
        self.streamThrottleInterval = streamThrottleInterval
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
            currentQueryRoute = nil
            sourceIsMarkdown = false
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
            currentQueryRoute = nil
            sourceIsMarkdown = false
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
            currentQueryRoute = nil
            sourceIsMarkdown = false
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
            currentQueryRoute = nil
            sourceIsMarkdown = false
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
            currentQueryRoute = nil
            sourceIsMarkdown = false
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
            currentQueryRoute = nil
            sourceIsMarkdown = false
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
        currentQueryRoute = nil
        sourceIsMarkdown = false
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
            currentQueryRoute = nil
            sourceIsMarkdown = false
            globalError = String(localized: "Empty text")
            return
        }

        cancelAll()
        clearCopyFeedback()
        globalError = nil

        let settings = querySettings()
        let hasExplicitRichSource = !attachments.isEmpty
            || trimmed.contains("\(SourceAttachmentReference.scheme):")
        let isMarkdown = hasExplicitRichSource || (
            !TextPreprocessor.prefersPreprocessingOverMarkdown(trimmed, options: settings.preprocessing)
                && MarkdownSupport.looksLikeMarkdown(trimmed)
        )

        let cleanedText: String
        let unquotedText: String
        if isMarkdown {
            cleanedText = trimmed
            unquotedText = trimmed
        } else {
            let preprocessed = TextPreprocessor.process(trimmed, options: settings.preprocessing)
            if preprocessed.isEmpty {
                cleanedText = trimmed
                unquotedText = trimmed
            } else {
                cleanedText = preprocessed.text
                unquotedText = preprocessed.unquotedText
            }
        }

        sourceText = cleanedText
        sourceAttachments = attachments
        sourceIsMarkdown = isMarkdown

        // Language detection: check sourceLanguage setting
        let forcedSource = Defaults[.sourceLanguage]
        let rawDetectedLanguage: String?

        if forcedSource != "auto" {
            // User specified a source language in the panel or settings
            rawDetectedLanguage = forcedSource
            detectionResult = nil
        } else {
            // Auto-detect with configurable threshold and hints
            let threshold = Defaults[.detectionConfidenceThreshold]
            let hints = buildLanguageHints()
            let result = LanguageDetector.detectWithConfidence(
                unquotedText, threshold: threshold, preferredSourceHints: hints
            )
            detectionResult = result
            rawDetectedLanguage = result.language
        }

        let routingConfig = isMarkdown
            ? QueryRoutingConfig(enableDictionary: false, enableSentence: false)
            : settings.routing
        let route = QueryRouter.route(
            cleanedText: cleanedText,
            unquotedText: unquotedText,
            configuredSource: forcedSource,
            detectedLanguage: rawDetectedLanguage,
            configuredTarget: Defaults[.targetLanguage],
            favoriteTargetCodes: Defaults[.favoriteTargetLanguages],
            config: routingConfig
        )

        currentQueryRoute = route
        detectedLanguage = route.sourceLanguage
        targetLanguage = route.targetLanguage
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
            launchProvider(provider, text: cleanedText, from: detectedLanguage, to: targetLanguage)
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

    /// Stop an in-flight provider, atomically locking any already-generated partial content
    /// before cancelling the underlying network/streaming task.
    func stopProvider(_ providerID: String) {
        guard canStopProvider(providerID) else { return }

        if let pipeline = activePipelines.removeValue(forKey: providerID) {
            pipeline.stop()
        } else {
            providerReasoning.removeValue(forKey: providerID)
            providerStates[providerID] = .awaitingUser
        }
        activeTasks.removeValue(forKey: providerID)?.cancel()
    }

    /// Retry a single provider that previously errored, was truncated, or was stopped by the user.
    func retryProvider(_ provider: any TranslationProvider) {
        guard phase == .active,
              !sourceText.isEmpty,
              providerStates[provider.id]?.isRetryable == true
        else { return }
        isRestoredSession = false
        activePipelines.removeValue(forKey: provider.id)?.cancel()
        activeTasks.removeValue(forKey: provider.id)?.cancel()
        providerReasoning.removeValue(forKey: provider.id)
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
        currentQueryRoute = nil
        sourceIsMarkdown = false
        activeSlots = []
        isPinned = false
    }

    // MARK: - Computed Helpers

    /// Effective session query mode (`.translation` when idle or forced by Markdown).
    var currentQueryMode: QueryMode {
        currentQueryRoute?.mode ?? .translation
    }

    /// Whether the current session routed into dictionary lookup mode.
    var isDictionaryMode: Bool {
        currentQueryMode == .dictionary
    }

    /// Quote-stripped headword for the current dictionary lookup, or `nil` outside dictionary mode.
    var dictionaryHeadword: String? {
        isDictionaryMode ? currentQueryRoute?.analysisText : nil
    }

    /// Whether the current query is a single English dictionary word eligible for word auto-pronunciation.
    var isSingleEnglishDictionaryWord: Bool {
        currentQueryRoute?.mode == .dictionary && currentQueryRoute?.analysis.dictionaryKind == .englishWord
    }

    /// Effective mode applied to a specific provider card.
    /// Traditional engines, Markdown sources, and custom System Prompt LLMs always run in `.translation`.
    func effectiveQueryMode(for provider: any TranslationProvider) -> QueryMode {
        guard provider.supportsStructuredAIPrompts,
              !sourceIsMarkdown,
              provider.customSystemPrompt == nil
        else {
            return .translation
        }
        return currentQueryMode
    }

    /// Whether the given provider slot currently has active in-flight work that can be stopped.
    func canStopProvider(_ providerID: String) -> Bool {
        guard phase == .active else { return false }
        return providerStates[providerID]?.isInFlight == true
    }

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
            case .awaitingUser, .completed, .stopped, .truncated, .error: return true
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
            case .completed, .stopped, .truncated, .error, .awaitingUser:
                state
            case .waiting, .translating, .streaming:
                .awaitingUser
            }
            normalizedStates[slot.id] = frozenState

            switch frozenState {
            case .completed, .stopped, .truncated:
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
            queryRoute: currentQueryRoute,
            sourceIsMarkdown: sourceIsMarkdown,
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
        currentQueryRoute = session.queryRoute
        sourceIsMarkdown = session.sourceIsMarkdown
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
    /// LLM providers also receive structured 3-mode chat messages via `TranslationRequestContext.$chatMessages`.
    private func launchProvider(
        _ provider: any TranslationProvider,
        text: String,
        from sourceLang: String?,
        to targetLang: String
    ) {
        let isMarkdown = sourceIsMarkdown
        let sendsMarkdown = isMarkdown && provider.acceptsMarkdownInput
        let providerText = (isMarkdown && !provider.acceptsMarkdownInput) ? MarkdownSupport.plainText(from: text) : text
        guard !providerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            providerStates[provider.id] = .error(message: String(localized: "Nothing to translate after removing images."))
            return
        }

        let chatMessages = buildChatMessages(
            for: provider,
            route: currentQueryRoute,
            providerText: providerText,
            sourceLang: sourceLang,
            targetLang: targetLang,
            sendsMarkdown: sendsMarkdown
        )
        let generation = translationGeneration
        let task = Task {
            await TranslationRequestContext.$sourceIsMarkdown.withValue(sendsMarkdown) {
                await TranslationRequestContext.$chatMessages.withValue(chatMessages) {
                    await runProvider(
                        provider,
                        text: providerText,
                        from: sourceLang,
                        to: targetLang,
                        generation: generation
                    )
                }
            }
        }
        activeTasks[provider.id] = task
    }

    private func buildChatMessages(
        for provider: any TranslationProvider,
        route: QueryRoute?,
        providerText: String,
        sourceLang: String?,
        targetLang: String,
        sendsMarkdown: Bool
    ) -> [AIChatMessage]? {
        guard provider.supportsStructuredAIPrompts else { return nil }

        let customPrompt = provider.customSystemPrompt
        let effectiveMode: QueryMode = sendsMarkdown ? .translation : (route?.mode ?? .translation)
        let promptText: String = if sendsMarkdown || customPrompt != nil {
            providerText
        } else if effectiveMode == .dictionary {
            route?.analysisText ?? providerText
        } else {
            route?.queryText ?? providerText
        }

        let request = PromptBuildRequest(
            mode: effectiveMode,
            text: promptText,
            sourceLanguage: route?.sourceLanguage ?? sourceLang,
            targetLanguage: route?.targetLanguage ?? targetLang,
            answerLanguage: route?.answerLanguage ?? targetLang,
            dictionaryKind: effectiveMode == .dictionary ? route?.analysis.dictionaryKind : nil,
            sourceIsMarkdown: sendsMarkdown,
            customSystemPrompt: customPrompt
        )
        return PromptBuilder.build(request)
    }

    private func runProvider(
        _ provider: any TranslationProvider,
        text: String,
        from sourceLang: String?,
        to targetLang: String,
        generation: Int
    ) async {
        guard !Task.isCancelled, generation == translationGeneration else { return }

        let pipeline = StreamTextPipeline(
            sourceText: text,
            throttleInterval: streamThrottleInterval
        ) { [weak self] update in
            self?.handlePipelineUpdate(update, for: provider.id, generation: generation)
        }
        activePipelines[provider.id] = pipeline

        defer {
            pipeline.cancel()
            if activePipelines[provider.id] === pipeline {
                activePipelines.removeValue(forKey: provider.id)
            }
            // Only clean up if not cancelled: when retryProvider() replaces a task,
            // the cancelled old task must not remove the new task's dictionary entry.
            if !Task.isCancelled {
                activeTasks.removeValue(forKey: provider.id)
            }
        }

        providerStates[provider.id] = .translating
        if provider.supportsReasoning, Defaults[.reasoningDisplay] != .off {
            providerReasoning[provider.id] = ProviderReasoning()
        }

        do {
            for try await event in provider.translateStream(text, from: sourceLang, to: targetLang) {
                guard !Task.isCancelled, generation == translationGeneration else { return }
                pipeline.append(event)
            }

            guard !Task.isCancelled, generation == translationGeneration else { return }
            pipeline.finish()
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, generation == translationGeneration else { return }
            pipeline.fail(error)
        }
    }

    private func handlePipelineUpdate(
        _ update: StreamTextPipeline.Update,
        for providerID: String,
        generation: Int
    ) {
        guard generation == translationGeneration else { return }

        switch update {
        case let .streaming(snapshot):
            if !snapshot.reasoning.isEmpty {
                providerReasoning[providerID]?.text = snapshot.reasoning
            }
            // Keep `.translating` while only reasoning chunks have arrived so thinking UI remains active.
            if snapshot.contentStarted {
                stampReasoningDurationIfNeeded(for: providerID)
                providerStates[providerID] = .streaming(partial: snapshot.content)
            }

        case let .completed(text):
            stampReasoningDurationIfNeeded(for: providerID)
            providerStates[providerID] = .completed(text: text)

        case let .stopped(partial):
            if partial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                providerReasoning.removeValue(forKey: providerID)
                providerStates[providerID] = .awaitingUser
            } else {
                if providerReasoning[providerID]?.duration == nil {
                    providerReasoning.removeValue(forKey: providerID)
                }
                providerStates[providerID] = .stopped(partial: partial)
            }

        case let .truncated(partial):
            stampReasoningDurationIfNeeded(for: providerID)
            providerStates[providerID] = .truncated(partial: partial)

        case let .failed(error):
            providerReasoning.removeValue(forKey: providerID)
            providerStates[providerID] = .error(message: error.localizedDescription)
        }
    }

    private func stampReasoningDurationIfNeeded(for providerID: String) {
        if let startedAt = providerReasoning[providerID]?.startedAt,
           providerReasoning[providerID]?.duration == nil {
            providerReasoning[providerID]?.duration = max(0, Date().timeIntervalSince(startedAt))
        }
    }

    private func cancelAll() {
        for (_, pipeline) in activePipelines {
            pipeline.cancel()
        }
        activePipelines.removeAll()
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
}

extension TranslationCoordinator.ProviderState {
    var copyableText: String? {
        switch self {
        case let .streaming(partial), let .stopped(partial), let .truncated(partial):
            partial
        case let .completed(text):
            text
        case .awaitingUser, .waiting, .translating, .error:
            nil
        }
    }

    var isInFlight: Bool {
        switch self {
        case .waiting, .translating, .streaming:
            true
        case .awaitingUser, .completed, .stopped, .truncated, .error:
            false
        }
    }

    var isStopped: Bool {
        if case .stopped = self { return true }
        return false
    }

    var isRetryable: Bool {
        switch self {
        case .error, .truncated, .stopped: true
        default: false
        }
    }
}
