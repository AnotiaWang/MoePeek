import AppKit
import Defaults
import SwiftUI

/// The SwiftUI content displayed inside the popup translation panel.
struct PopupView: View {
    let coordinator: TranslationCoordinator
    var onDismiss: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    @State private var editableText: String = ""
    @State private var expandedProviders: Set<String> = []
    @State private var autoPlayedGeneration: Int = -1
    @Environment(\.ttsCoordinator) private var ttsCoordinator
    @State private var sourceLang: String = Defaults[.sourceLanguage]
    @State private var targetLang: String = SupportedLanguages.resolvedTarget(
        Defaults[.targetLanguage],
        favoriteCodes: Defaults[.favoriteTargetLanguages]
    )
    @State private var inputHeight: CGFloat = CGFloat(Defaults[.popupInputHeight])
    @State private var resultLayout = PopupResultLayout()
    var onResultLayoutChange: ((PopupResultLayout) -> Void)?
    @Default(.popupFontSize) private var fontSize
    @Default(.popupFontName) private var fontName
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let inputMinHeight: CGFloat = 40
    private let contentHorizontalPadding: CGFloat = PopupMetrics.contentHorizontalPadding
    private let scrollBottomMargin: CGFloat = 14

    private var inputSixLineHeight: CGFloat {
        let editorLineHeight = NSFont.popup(name: fontName, size: CGFloat(fontSize)).lineHeight
        let controlRowHeight: CGFloat = 24
        let lineSpacingTotal: CGFloat = 3 * 5
        return ceil(editorLineHeight * 6 + lineSpacingTotal + controlRowHeight + 8)
    }

    private var maxInputHeight: CGFloat {
        // Reserve 120pt for language bar + results, while capping the editor at six visible lines.
        let containerHeight = resultLayout.containerHeight ?? CGFloat(Defaults[.popupDefaultHeight])
        let availableHeight = max(containerHeight - 120, inputMinHeight)
        return max(inputMinHeight, min(inputSixLineHeight, availableHeight))
    }

    private var panelShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: PopupMetrics.panelCornerRadius, style: .continuous)
    }

    private var usesNativeLiquidGlass: Bool {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !reduceTransparency {
            return true
        }
        #endif
        return false
    }

    private var panelBorderColor: Color {
        if colorSchemeContrast == .increased {
            return Color.primary.opacity(0.38)
        }
        return colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.09)
    }

    private var panelBorderWidth: CGFloat {
        if colorSchemeContrast == .increased { return 1 }
        return colorScheme == .dark ? 0.75 : 0.5
    }

    var body: some View {
        let base = VStack(alignment: .leading, spacing: 0) {
            switch coordinator.phase {
            case .idle:
                EmptyView()

            case .active:
                activeContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if reduceTransparency {
                Color(nsColor: .windowBackgroundColor)
            }
        }
        .background(
            GeometryReader { geo in
                Color.clear
                    .preference(
                        key: PopupResultLayoutPreferenceKey.self,
                        value: PopupResultLayout(containerHeight: geo.size.height)
                    )
            }
        )
        .onPreferenceChange(PopupResultLayoutPreferenceKey.self) { layout in
            resultLayout = layout
            clampInputHeightToAllowedRange()
            onResultLayoutChange?(layout)
        }
        .overlay(alignment: .bottomTrailing) {
            ResizeGripView(
                translationGeneration: coordinator.translationGeneration,
                onResizeEnd: reportResultLayout
            )
        }
        .clipShape(panelShape)
        .overlay {
            if !usesNativeLiquidGlass || colorSchemeContrast == .increased {
                panelShape
                    .strokeBorder(panelBorderColor, lineWidth: panelBorderWidth)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: coordinator.sourceText) { _, newValue in
            editableText = newValue
            if coordinator.isRestoredSession {
                autoPlayedGeneration = coordinator.translationGeneration
                return
            }
            if Defaults[.ttsAutoPlaySource],
               !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let tts = ttsCoordinator
            {
                let lang = coordinator.detectedLanguage ?? Defaults[.sourceLanguage]
                tts.speak(MarkdownSupport.speakableText(newValue), language: lang)
            }
        }
        .onChange(of: coordinator.targetLanguage) { _, newValue in
            targetLang = newValue
        }
        .onAppear {
            editableText = coordinator.sourceText
            sourceLang = Defaults[.sourceLanguage]
            targetLang = coordinator.targetLanguage
            expandedProviders = Set(coordinator.activeSlots.map(\.id))
            clampInputHeightToAllowedRange()

            if coordinator.isRestoredSession {
                autoPlayedGeneration = coordinator.translationGeneration
            } else if Defaults[.ttsAutoPlaySource],
                      !coordinator.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let tts = ttsCoordinator
            {
                let lang = coordinator.detectedLanguage ?? Defaults[.sourceLanguage]
                tts.speak(MarkdownSupport.speakableText(coordinator.sourceText), language: lang)
            } else {
                handleWordAutoPlayIfNeeded()
            }
        }
        .onChange(of: coordinator.translationGeneration) { _, _ in
            expandedProviders = Set(coordinator.activeSlots.map(\.id))
            if coordinator.isRestoredSession {
                autoPlayedGeneration = coordinator.translationGeneration
            } else {
                handleWordAutoPlayIfNeeded()
            }
        }
        .onChange(of: coordinator.copiedProviderID) { _, providerID in
            guard let providerID else { return }
            expandedProviders.insert(providerID)
        }
        .onChange(of: coordinator.providerStates) { _, newStates in
            handleAutoPlay(states: newStates)
        }

        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            base.containerShape(.rect(cornerRadius: PopupMetrics.panelCornerRadius, style: .continuous))
        } else {
            base
        }
        #else
        base
        #endif
    }

    private var pinButton: some View {
        Button {
            coordinator.isPinned.toggle()
        } label: {
            Label(
                coordinator.isPinned ? "Unpin Popup" : "Pin Popup",
                systemImage: coordinator.isPinned ? "pin.fill" : "pin"
            )
            .labelStyle(.iconOnly)
        }
        .buttonStyle(PopupIconButtonStyle(isActive: coordinator.isPinned))
        .help(coordinator.isPinned ? "Unpin Popup" : "Pin Popup")
        .accessibilityValue(coordinator.isPinned ? "Pinned" : "Unpinned")
        .background { InteractiveMarker() }
    }

    // MARK: - Active Content

    @ViewBuilder
    private var activeContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Global error (no providers, permissions, etc.)
            if let message = coordinator.globalError {
                globalErrorView(message: message)
            } else {
                // Source input
                SourceInputView(
                    text: $editableText,
                    sourceLanguage: coordinator.detectedLanguage ?? sourceLang,
                    onSubmit: {
                        coordinator.translate(editableText)
                    },
                    onCopyAndClose: {
                        copySourceAndClose()
                    },
                    onSwapLanguages: {
                        swapLanguages()
                    },
                    onContentHeightChange: { preferredHeight in
                        expandInputHeightIfNeeded(for: preferredHeight)
                    },
                    attachments: coordinator.sourceAttachments
                )
                .frame(height: inputHeight)
                .padding(.horizontal, contentHorizontalPadding)
                .padding(.top, contentHorizontalPadding)
                .padding(.bottom, 4)

                DraggableDividerView(
                    inputHeight: $inputHeight,
                    minHeight: inputMinHeight,
                    maxHeight: maxInputHeight,
                    horizontalPadding: contentHorizontalPadding,
                    onDragEnd: { Defaults[.popupInputHeight] = Int(inputHeight) }
                )

                // Language bar + divider + settings + pin
                HStack(spacing: 4) {
                    LanguageBarView(
                        sourceLanguage: $sourceLang,
                        detectedLanguage: coordinator.detectedLanguage,
                        detectionConfidence: coordinator.detectionResult?.confidence,
                        targetLanguage: $targetLang,
                        onSwap: {
                            swapLanguages()
                        }
                    )

                    Divider()
                        .frame(height: 14)
                        .padding(.horizontal, 2)

                    Button {
                        onOpenSettings?()
                    } label: {
                        Label("Open Settings…", systemImage: "gearshape")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(PopupIconButtonStyle())
                    .help("Open Settings… (⌘,)")
                    .background { InteractiveMarker() }

                    pinButton
                }
                .padding(.horizontal, contentHorizontalPadding)
                .padding(.vertical, 4)
                .onChange(of: targetLang) { _, newValue in
                    Defaults[.targetLanguage] = newValue
                    // Skip retranslation when this change came from coordinator sync
                    guard newValue != coordinator.targetLanguage else { return }
                    if !editableText.isEmpty {
                        coordinator.translate(editableText)
                    }
                }
                .onChange(of: sourceLang) { _, newValue in
                    Defaults[.sourceLanguage] = newValue
                    if !editableText.isEmpty {
                        coordinator.translate(editableText)
                    }
                }

                Divider()
                    .padding(.horizontal, contentHorizontalPadding)

                // Provider results
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(Array(coordinator.activeSlots.enumerated()), id: \.element.id) { index, provider in
                            if let state = coordinator.providerStates[provider.id] {
                                ProviderResultCard(
                                    provider: provider,
                                    state: state,
                                    targetLanguage: targetLang,
                                    reasoning: coordinator.providerReasoning[provider.id],
                                    isExpanded: expandedBinding(for: provider.id),
                                    isCopyFeedbackActive: coordinator.copiedProviderID == provider.id,
                                    copyFeedbackGeneration: coordinator.copyFeedbackGeneration,
                                    displayIndex: index,
                                    queryMode: coordinator.effectiveQueryMode(for: provider),
                                    dictionaryHeadword: coordinator.dictionaryHeadword,
                                    sourceLanguage: coordinator.currentQueryRoute?.sourceLanguage ?? coordinator.detectedLanguage,
                                    canStop: coordinator.canStopProvider(provider.id),
                                    onCopy: {
                                        coordinator.copyResult(forProviderID: provider.id)
                                    },
                                    onTranslate: {
                                        coordinator.translateProvider(provider)
                                    },
                                    onStop: {
                                        coordinator.stopProvider(provider.id)
                                    },
                                    onRetry: {
                                        coordinator.retryProvider(provider)
                                    },
                                    attachments: coordinator.sourceAttachments
                                )
                            }
                        }
                    }
                    .padding(.horizontal, contentHorizontalPadding)
                    .padding(.top, 6)
                    .background {
                        GeometryReader { geometry in
                            Color.clear
                                .preference(
                                    key: PopupResultLayoutPreferenceKey.self,
                                    value: PopupResultLayout(contentHeight: geometry.size.height + scrollBottomMargin)
                                )
                        }
                    }
                }
                .contentMargins(.bottom, scrollBottomMargin, for: .scrollContent)
                .background {
                    GeometryReader { geometry in
                        Color.clear
                            .preference(
                                key: PopupResultLayoutPreferenceKey.self,
                                value: PopupResultLayout(viewportHeight: geometry.size.height)
                            )
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func globalErrorView(message: String) -> some View {
        let action = globalErrorAction(for: message)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.body)
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)

                Text(message)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    onDismiss?()
                } label: {
                    Label("Close", systemImage: "xmark")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(PopupIconButtonStyle())
                .help("Close (Esc)")
                .background { InteractiveMarker() }
            }

            if let action {
                HStack {
                    Spacer()
                    Button(action.title) {
                        action.handler()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .background { InteractiveMarker() }
                }
            }
        }
        .padding(contentHorizontalPadding)
    }

    private struct GlobalErrorAction {
        let title: LocalizedStringKey
        let handler: () -> Void
    }

    private func globalErrorAction(for message: String) -> GlobalErrorAction? {
        let accessibilityMsg = String(localized: "Accessibility permission not granted. Open System Settings… to enable it.")
        let screenRecordingMsg = String(localized: "Screen recording permission not granted. Open System Settings… to enable it.")
        let noProvidersMsg = String(localized: "No providers enabled. Enable at least one in Settings.")

        if message == accessibilityMsg {
            return GlobalErrorAction(title: "Open System Settings…") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                    NSWorkspace.shared.open(url)
                }
                onDismiss?()
            }
        }
        if message == screenRecordingMsg {
            return GlobalErrorAction(title: "Open System Settings…") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                    NSWorkspace.shared.open(url)
                }
                onDismiss?()
            }
        }
        if message == noProvidersMsg {
            return GlobalErrorAction(title: "Open Settings…") {
                onOpenSettings?()
            }
        }
        return nil
    }

    // MARK: - Helpers

    private func reportResultLayout() {
        onResultLayoutChange?(resultLayout)
    }

    private func expandedBinding(for id: String) -> Binding<Bool> {
        Binding(
            get: { expandedProviders.contains(id) },
            set: { isExpanded in
                if isExpanded {
                    expandedProviders.insert(id)
                } else {
                    expandedProviders.remove(id)
                }
            }
        )
    }

    private func clampInputHeightToAllowedRange() {
        let clamped = min(max(inputHeight, inputMinHeight), maxInputHeight)
        guard clamped != inputHeight else { return }
        inputHeight = clamped
    }

    /// Reflow the input height to follow content. Grows up to `maxInputHeight` and
    /// shrinks back down to the user-set baseline (persisted in `popupInputHeight`),
    /// so deleting pasted long text reclaims the space.
    private func expandInputHeightIfNeeded(for preferredHeight: CGFloat) {
        let baseline = min(max(CGFloat(Defaults[.popupInputHeight]), inputMinHeight), maxInputHeight)
        let targetHeight = min(max(preferredHeight, baseline), maxInputHeight)
        guard abs(targetHeight - inputHeight) > 0.5 else { return }
        inputHeight = targetHeight
    }

    private func swapLanguages() {
        let effectiveSource = sourceLang == "auto"
        ? (coordinator.detectedLanguage ?? targetLang)
        : sourceLang
        // When auto-detect has no result yet, effectiveSource falls back
        // to targetLang and swap becomes a no-op
        guard effectiveSource != targetLang else { return }
        sourceLang = targetLang
        targetLang = effectiveSource
    }

    private func copySourceAndClose() {
        let source = MarkdownSupport.removingAttachmentPlaceholders(editableText)
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(source, forType: .string) else { return }
        onDismiss?()
    }

    private func handleWordAutoPlayIfNeeded() {
        guard let tts = ttsCoordinator,
              coordinator.isSingleEnglishDictionaryWord,
              let headword = coordinator.dictionaryHeadword
        else { return }

        let language = coordinator.currentQueryRoute?.sourceLanguage ?? "en"
        if tts.autoPlayWordIfEligible(
            headword,
            language: language,
            isDictionaryWord: true,
            generation: coordinator.translationGeneration,
            isRestoredSession: coordinator.isRestoredSession
        ) {
            autoPlayedGeneration = coordinator.translationGeneration
        }
    }

    private func handleAutoPlay(states: [String: TranslationCoordinator.ProviderState]) {
        if coordinator.isRestoredSession {
            autoPlayedGeneration = coordinator.translationGeneration
            return
        }
        guard Defaults[.ttsAutoPlayTarget],
              let tts = ttsCoordinator,
              coordinator.translationGeneration != autoPlayedGeneration else { return }

        let preferredProvider = Defaults[.ttsAutoPlayTargetProvider]

        let completedText: String?
        if preferredProvider == "first" {
            // Auto-play the first provider (in display order) that has completed
            completedText = coordinator.activeSlots
                .lazy
                .compactMap { provider -> String? in
                    if case .completed(let text) = states[provider.id] { return text }
                    return nil
                }
                .first
        } else {
            // Wait for the specific provider to complete
            if case .completed(let text) = states[preferredProvider] {
                completedText = text
            } else {
                completedText = nil
            }
        }

        if let text = completedText {
            autoPlayedGeneration = coordinator.translationGeneration
            tts.speak(MarkdownSupport.speakableText(text), language: targetLang)
        }
    }
}

// Collect one layout pass before reporting sizes; separate state callbacks can mix
// a new viewport height with the previous container height and keep resizing the panel.
private struct PopupResultLayoutPreferenceKey: PreferenceKey {
    static var defaultValue: PopupResultLayout { PopupResultLayout() }

    static func reduce(value: inout PopupResultLayout, nextValue: () -> PopupResultLayout) {
        let next = nextValue()
        if let height = next.contentHeight { value.contentHeight = height }
        if let height = next.viewportHeight { value.viewportHeight = height }
        if let height = next.containerHeight { value.containerHeight = height }
    }
}

// MARK: - Resize Grip

/// A draggable grip in the bottom-right corner for resizing the popup panel.
/// Uses SwiftUI DragGesture with NSEvent.mouseLocation (screen coordinates) to avoid
/// EXC_BAD_ACCESS caused by overriding mouse events on NSPanel with NSHostingView.
private struct ResizeGripView: View {
    let translationGeneration: Int
    let onResizeEnd: () -> Void
    @Environment(\.popupPanel) private var panel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragStartMouse: NSPoint?
    @State private var dragStartFrame: NSRect?
    @State private var isHovering = false

    private var resizeCursor: NSCursor {
        .frameResize(position: .bottomRight, directions: .all)
    }

    private var isActive: Bool {
        isHovering || dragStartMouse != nil
    }

    var body: some View {
        Canvas { context, size in
            let lineCount = 3
            let spacing: CGFloat = 3
            let lineWidth: CGFloat = 1
            let totalSize = CGFloat(lineCount - 1) * spacing

            for i in 0..<lineCount {
                let offset = CGFloat(i) * spacing
                let start = CGPoint(x: size.width - totalSize + offset, y: size.height)
                let end = CGPoint(x: size.width, y: size.height - totalSize + offset)
                var path = Path()
                path.move(to: start)
                path.addLine(to: end)
                context.stroke(path, with: .color(.secondary.opacity(0.65)), lineWidth: lineWidth)
            }
        }
        .frame(width: 12, height: 12)
        .opacity(isActive ? 1 : 0.001)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: isActive)
        .padding(5)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { _ in
                    let mouse = NSEvent.mouseLocation
                    if dragStartMouse == nil {
                        dragStartMouse = mouse
                        dragStartFrame = panel?.frame
                    }
                    guard let start = dragStartMouse,
                          let initial = dragStartFrame,
                          let panel else { return }

                    let deltaX = mouse.x - start.x
                    let deltaY = mouse.y - start.y
                    panel.isUserResizing = true

                    let newW = min(max(initial.width + deltaX, panel.minSize.width), panel.maxSize.width)
                    let newH = min(max(initial.height - deltaY, panel.minSize.height), panel.maxSize.height)

                    // Keep top-left corner fixed
                    let newY = initial.maxY - newH
                    panel.setFrame(
                        NSRect(x: initial.origin.x, y: newY, width: newW, height: newH),
                        display: true
                    )
                }
                .onEnded { _ in
                    if let panel {
                        Defaults[.popupDefaultWidth] = Int(panel.frame.width)
                        if let initial = dragStartFrame,
                           abs(panel.frame.height - initial.height) > 8 {
                            Defaults[.popupDefaultHeight] = Int(panel.frame.height)
                            panel.manualResizeGeneration = translationGeneration
                        }
                        panel.isUserResizing = false
                        onResizeEnd()
                    }
                    dragStartMouse = nil
                    dragStartFrame = nil
                }
        )
        .onDisappear { panel?.isUserResizing = false }
        .background {
            ZStack {
                InteractiveMarker()
                CursorRectView(cursor: resizeCursor)
                NonActivatingHoverTracking { hovering in
                    isHovering = hovering
                }
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Draggable Divider

/// A horizontal divider between the source input and translation results that can be
/// dragged vertically to resize the input area.
private struct DraggableDividerView: View {
    @Binding var inputHeight: CGFloat
    let minHeight: CGFloat
    let maxHeight: CGFloat
    let horizontalPadding: CGFloat
    let onDragEnd: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragStartMouse: CGFloat?
    @State private var dragStartHeight: CGFloat?
    @State private var isHovering = false

    private var isActive: Bool {
        isHovering || dragStartMouse != nil
    }

    var body: some View {
        ZStack {
            Divider()
                .opacity(isActive ? 0.9 : 1)
                .padding(.horizontal, horizontalPadding)

            Capsule()
                .fill(Color.secondary.opacity(isActive ? 0.55 : 0))
                .frame(width: 28, height: 3)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: isActive)
        }
        .frame(height: 10)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { _ in
                    let mouseY = NSEvent.mouseLocation.y
                    if dragStartMouse == nil {
                        dragStartMouse = mouseY
                        dragStartHeight = inputHeight
                    }
                    guard let startY = dragStartMouse, let startH = dragStartHeight else { return }
                    // Screen Y points up; dragging down decreases mouseY but should increase inputHeight
                    let delta = startY - mouseY
                    let newHeight = startH + delta
                    inputHeight = min(max(newHeight, minHeight), maxHeight)
                }
                .onEnded { _ in
                    dragStartMouse = nil
                    dragStartHeight = nil
                    onDragEnd()
                }
        )
        .background {
            ZStack {
                InteractiveMarker()
                CursorRectView(cursor: .resizeUpDown)
                NonActivatingHoverTracking { hovering in
                    isHovering = hovering
                }
            }
        }
    }
}

// MARK: - Icon Button Style & Non-Activating Hover Tracking

/// Toolbar-style icon button with ≥24×24pt hit target, continuous rounded hover/press plate,
/// and reliable hover detection inside non-activating panels.
struct PopupIconButtonStyle: ButtonStyle {
    var isActive: Bool = false
    var size: CGFloat = PopupMetrics.iconButtonSize

    func makeBody(configuration: Configuration) -> some View {
        PopupIconButtonBody(
            configuration: configuration,
            isActive: isActive,
            size: size
        )
    }
}

private struct PopupIconButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let isActive: Bool
    let size: CGFloat

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var fillColor: Color {
        guard isEnabled else { return .clear }
        if configuration.isPressed {
            return Color.primary.opacity(0.14)
        }
        if isHovered {
            return Color.primary.opacity(0.08)
        }
        if isActive {
            return Color.accentColor.opacity(0.12)
        }
        return .clear
    }

    var body: some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
            .opacity(isEnabled ? 1 : 0.35)
            .frame(minWidth: size, minHeight: size)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(fillColor)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.94 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
            .background {
                NonActivatingHoverTracking { hovering in
                    isHovered = hovering
                }
            }
    }
}

/// Tracks hover state reliably even when the hosting `NSPanel` is non-activating and not key.
struct NonActivatingHoverTracking: NSViewRepresentable {
    let onHoverChange: (Bool) -> Void

    func makeNSView(context: Context) -> HoverTrackingNSView {
        let view = HoverTrackingNSView()
        view.onHoverChange = onHoverChange
        return view
    }

    func updateNSView(_ nsView: HoverTrackingNSView, context: Context) {
        nsView.onHoverChange = onHoverChange
    }
}

final class HoverTrackingNSView: NSView {
    var onHoverChange: ((Bool) -> Void)?
    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChange?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChange?(false)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            onHoverChange?(false)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Registers an AppKit cursor rect without mutating the global `NSCursor` stack.
struct CursorRectView: NSViewRepresentable {
    let cursor: NSCursor

    func makeNSView(context: Context) -> CursorRectNSView {
        CursorRectNSView(cursor: cursor)
    }

    func updateNSView(_ nsView: CursorRectNSView, context: Context) {
        if nsView.cursor !== cursor {
            nsView.cursor = cursor
            nsView.window?.invalidateCursorRects(for: nsView)
        }
    }
}

final class CursorRectNSView: NSView {
    var cursor: NSCursor

    init(cursor: NSCursor) {
        self.cursor = cursor
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func resetCursorRects() {
        discardCursorRects()
        addCursorRect(bounds, cursor: cursor)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - Interactive Marker

/// NSView marker placed as `.background()` on SwiftUI gesture views.
/// `PopupPanel.sendEvent` checks for this marker to prevent window dragging
/// over areas that handle their own drag gestures (divider, resize grip).
final class InteractiveMarkerView: NSView {
    override var mouseDownCanMoveWindow: Bool { false }
}

struct InteractiveMarker: NSViewRepresentable {
    func makeNSView(context: Context) -> InteractiveMarkerView { InteractiveMarkerView() }
    func updateNSView(_: InteractiveMarkerView, context: Context) {}
}
