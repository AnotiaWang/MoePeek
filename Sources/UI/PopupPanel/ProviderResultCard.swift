import AppKit
import Defaults
import SwiftUI

/// A collapsible card showing a single provider's translation result.
struct ProviderResultCard: View {
    let provider: any TranslationProvider
    let state: TranslationCoordinator.ProviderState
    let targetLanguage: String
    let reasoning: TranslationCoordinator.ProviderReasoning?
    @Binding var isExpanded: Bool
    let isCopyFeedbackActive: Bool
    let copyFeedbackGeneration: Int
    var displayIndex: Int? = nil
    var queryMode: QueryMode = .translation
    var dictionaryHeadword: String? = nil
    var sourceLanguage: String? = nil
    var canStop: Bool = false
    var onCopy: (() -> Void)?
    var onTranslate: (() -> Void)?
    var onStop: (() -> Void)?
    var onRetry: (() -> Void)?
    var attachments: [String: SourceImageAttachment] = [:]
    @State private var isCopyPulsing = false
    @State private var isHeaderHovered = false
    @State private var pulseTask: Task<Void, Never>?
    @Default(.popupFontSize) private var fontSize
    @Default(.popupFontName) private var fontName
    @Default(.ttsAccent) private var ttsAccent
    @Default(.renderMarkdownResults) private var renderMarkdownResults
    @Default(.resultViewMode) private var resultViewMode
    @Default(.reasoningDisplay) private var reasoningDisplay
    @State private var showsFullReasoning = false
    @Environment(\.ttsCoordinator) private var ttsCoordinator
    @Environment(\.popupPanel) private var popupPanel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var cardBackgroundColor: Color {
        reduceTransparency ? Color(nsColor: .controlBackgroundColor) : Color(nsColor: .quaternarySystemFill)
    }

    private var cardBorderColor: Color {
        Color(nsColor: .separatorColor).opacity(colorSchemeContrast == .increased ? 0.9 : 0.55)
    }

    private var cardBorderWidth: CGFloat {
        colorSchemeContrast == .increased ? 1 : 0.5
    }

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 0) {
            // Header — always visible
            HStack(spacing: 4) {
                header
                if let reasoning, let duration = reasoning.duration, reasoningDisplay != .off {
                    reasoningChip(reasoning, duration: duration)
                }
                headerActionButton
            }
            .padding(.horizontal, 8)
            .background(isHeaderHovered ? Color.primary.opacity(0.05) : .clear)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHeaderHovered)

            // Body — visible when expanded
            if isExpanded {
                Divider()
                    .padding(.horizontal, 8)

                bodyContent
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
            }
        }
        .onChange(of: reasoning?.startedAt) { _, _ in showsFullReasoning = false }
        .onChange(of: copyFeedbackGeneration) { _, _ in
            guard isCopyFeedbackActive else { return }
            pulseTask?.cancel()
            guard !reduceMotion else {
                isCopyPulsing = false
                return
            }
            withAnimation(.spring(response: 0.18, dampingFraction: 0.55)) {
                isCopyPulsing = true
            }
            pulseTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
                withAnimation(.spring(response: 0.22, dampingFraction: 0.8)) {
                    isCopyPulsing = false
                }
            }
        }
        .onDisappear {
            pulseTask?.cancel()
            pulseTask = nil
        }

        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let concentric = ConcentricRectangle(
                corners: .concentric(minimum: .fixed(PopupMetrics.cardCornerRadius)),
                isUniform: true
            )
            content
                .background(cardBackgroundColor, in: concentric)
                .clipShape(concentric)
                .overlay(
                    concentric
                        .stroke(cardBorderColor, lineWidth: cardBorderWidth)
                        .allowsHitTesting(false)
                )
        } else {
            legacyStyledCard(content)
        }
        #else
        legacyStyledCard(content)
        #endif
    }

    private func legacyStyledCard<Content: View>(_ content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: PopupMetrics.cardCornerRadius, style: .continuous)
        return content
            .background(cardBackgroundColor, in: shape)
            .clipShape(shape)
            .overlay(
                shape
                    .strokeBorder(cardBorderColor, lineWidth: cardBorderWidth)
                    .allowsHitTesting(false)
            )
    }

    private var header: some View {
        Button {
            if reduceMotion {
                isExpanded.toggle()
            } else {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isExpanded.toggle()
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 10)
                    .accessibilityHidden(true)

                ProviderIconView(provider: provider, font: .callout, size: 15)
                    .foregroundStyle(.secondary)

                Text(provider.displayName)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(constrainsTitleToSingleLine ? 1 : nil)

                QueryModeBadge(mode: queryMode)

                Spacer(minLength: 4)

                statusIndicator
            }
            .padding(.vertical, 6)
            .frame(minHeight: PopupMetrics.iconButtonSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(isExpanded ? "Collapse translation result" : "Expand translation result")
        .background {
            ZStack {
                InteractiveMarker()
                NonActivatingHoverTracking { hovering in
                    isHeaderHovered = hovering
                }
            }
        }
    }

    private var constrainsTitleToSingleLine: Bool {
        queryMode != .translation
            || canStop
            || state.isStopped
            || (reasoning != nil && reasoningDisplay != .off)
    }

    @ViewBuilder
    private var headerActionButton: some View {
        if canStop, let onStop {
            Button(action: onStop) {
                Label("Stop", systemImage: "stop.circle.fill")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(PopupIconButtonStyle())
            .help("Stop")
            .accessibilityLabel("Stop")
            .background { InteractiveMarker() }
        } else if state.isStopped, let onRetry {
            Button(action: onRetry) {
                Label("Retry", systemImage: "arrow.clockwise")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(PopupIconButtonStyle())
            .help("Retry")
            .accessibilityLabel("Retry")
            .background { InteractiveMarker() }
        }
    }

    private func thinkingStatus(_ reasoning: TranslationCoordinator.ProviderReasoning) -> some View {
        HStack(spacing: 8) {
            TimelineView(.periodic(from: reasoning.startedAt, by: 0.1)) { context in
                let seconds = max(0, context.date.timeIntervalSince(reasoning.startedAt))
                let formatted = seconds.formatted(.number.precision(.fractionLength(1)))
                Text("Thinking · \(formatted)s")
                    .monospacedDigit()
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            if reasoningDisplay == .livePreview {
                Text(String(reasoning.text.suffix(240)))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
    }

    @ViewBuilder
    private func reasoningChip(_ reasoning: TranslationCoordinator.ProviderReasoning, duration: TimeInterval) -> some View {
        let formatted = duration.formatted(.number.precision(.fractionLength(1)))
        if !reasoning.text.isEmpty {
            ReasoningChipButton(
                formattedDuration: formatted,
                reasoningText: reasoning.text,
                isPresented: $showsFullReasoning,
                popupPanel: popupPanel
            )
        } else {
            Text("Thought for \(formatted)s")
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(.quaternary, in: Capsule())
        }
    }

    private func isSpeaking(_ text: String) -> Bool {
        ttsCoordinator?.isPlaying(text) ?? false
    }

    private var copyHelpText: String {
        if let displayIndex, displayIndex < 9 {
            return String(localized: "Copy (⌘\(displayIndex + 1))")
        }
        return String(localized: "Copy")
    }

    // MARK: - Status Indicator

    @ViewBuilder
    private var statusIndicator: some View {
        switch state {
        case .awaitingUser:
            Image(systemName: "play.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Ready to translate")
        case .waiting:
            Circle()
                .fill(.tertiary)
                .frame(width: 6, height: 6)
                .accessibilityLabel("Waiting")
        case .translating:
            ProgressView()
                .controlSize(.mini)
                .accessibilityLabel("Translating")
        case .streaming:
            ProgressView()
                .controlSize(.mini)
                .accessibilityLabel("Translating")
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.callout)
                .foregroundStyle(.green)
                .accessibilityLabel("Completed")
        case .stopped:
            HStack(spacing: 3) {
                Image(systemName: "stop.circle")
                    .font(.caption)
                Text("Stopped")
                    .font(.caption2.weight(.medium))
            }
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Stopped")
        case .truncated:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.orange)
                .accessibilityLabel("Output truncated")
        case .error:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.red)
                .accessibilityLabel("Translation failed")
        }
    }

    // MARK: - Body Content

    @ViewBuilder
    private var bodyContent: some View {
        switch state {
        case .awaitingUser:
            HStack(spacing: 8) {
                Text("Ready to translate.")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                Spacer()

                if let onTranslate {
                    Button(action: onTranslate) {
                        Label("Translate", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
            .background { InteractiveMarker() }
        case .waiting:
            Text("Waiting…")
                .font(.callout)
                .foregroundStyle(.tertiary)
        case .translating:
            if let reasoning, reasoningDisplay != .off {
                thinkingStatus(reasoning)
            } else {
                Text("Translating…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        case let .streaming(partial):
            resultContent(partial, isSettled: false)
        case let .completed(text):
            resultContent(text, isSettled: true)
        case let .stopped(partial):
            resultContent(partial, isSettled: true)
        case let .truncated(partial):
            VStack(alignment: .leading, spacing: 4) {
                resultContent(partial, isSettled: false)
                translationIssue(TranslationError.outputTokenLimitReached.localizedDescription, color: .orange)
            }
        case let .error(message):
            translationIssue(message, color: .red)
        }
    }

    private func translationIssue(_ message: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(color)

            if let onRetry {
                HStack {
                    Spacer()
                    Button(action: onRetry) {
                        Label("Retry", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .background { InteractiveMarker() }
    }

    private func resultContent(_ text: String, isSettled: Bool) -> some View {
        let canSpeak = isSettled
        let looksLikeMarkdown = MarkdownSupport.looksLikeMarkdown(text)
            || (queryMode == .dictionary && MarkdownSupport.hasDictionaryEmphasis(text))
        let offersMarkdown = isSettled && renderMarkdownResults && looksLikeMarkdown
        let hasAttachments = offersMarkdown && attachments.keys.contains { SourceAttachmentReference.references($0, in: text) }
        let viewMode = (resultViewMode == .rich && !hasAttachments) ? .rendered : resultViewMode
        let displayedViewMode: ResultViewMode = offersMarkdown ? viewMode : .source
        let font = Font.popup(name: fontName, size: CGFloat(fontSize))
        let spokenText = MarkdownSupport.speakableText(text)
        let showsDictionaryHeadword = DictionaryHeadwordPolicy.shouldDisplayHeadword(
            dictionaryHeadword,
            mode: queryMode,
            sourceLanguage: sourceLanguage
        ) && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return VStack(alignment: .leading, spacing: PopupMetrics.dictionaryResultsTopInset) {
            if showsDictionaryHeadword, let dictionaryHeadword {
                DictionaryHeadwordView(
                    headword: dictionaryHeadword,
                    sourceLanguage: sourceLanguage
                )
            }

            Group {
                if offersMarkdown && viewMode != .source {
                    MarkdownResultView(
                        text: text,
                        font: font,
                        attachments: attachments,
                        showsAttachments: viewMode == .rich,
                        highlightsEmphasis: queryMode == .dictionary
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(text)
                        .font(font)
                        .lineSpacing(3)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .phaseAnimator([1.0, 0.0], trigger: displayedViewMode) { content, opacity in
                content.opacity(reduceMotion ? 1.0 : opacity)
            } animation: { opacity in
                (reduceMotion || opacity == 0.0) ? nil : .easeInOut(duration: 0.2)
            }
            .contextMenu {
                if let onCopy {
                    Button {
                        onCopy()
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                }
                if canSpeak, let ttsCoordinator {
                    Button {
                        if isSpeaking(spokenText) {
                            ttsCoordinator.stop()
                        } else {
                            ttsCoordinator.speak(spokenText, language: targetLanguage)
                        }
                    } label: {
                        Label(
                            isSpeaking(spokenText) ? "Stop Speaking" : "Speak",
                            systemImage: isSpeaking(spokenText) ? "speaker.slash" : "speaker.wave.2"
                        )
                    }
                }
                if let onRetry {
                    Divider()
                    Button {
                        onRetry()
                    } label: {
                        Label("Retry", systemImage: "arrow.clockwise")
                    }
                }
            }

            if offersMarkdown || (canSpeak && ttsCoordinator != nil) || onCopy != nil {
                HStack(spacing: 6) {
                    Spacer()

                    if offersMarkdown {
                        Picker("View", selection: Binding(get: { viewMode }, set: { resultViewMode = $0 })) {
                            Text("Source").tag(ResultViewMode.source)
                            Text("Markdown").tag(ResultViewMode.rendered)
                            if hasAttachments {
                                Text("Rich Text").tag(ResultViewMode.rich)
                            }
                        }
                        .pickerStyle(.segmented)
                        .controlSize(.small)
                        .labelsHidden()
                        .fixedSize()
                        .help("Switch result view")
                    }

                    if canSpeak, let ttsCoordinator {
                        let speaking = isSpeaking(spokenText)
                        Button {
                            if speaking {
                                ttsCoordinator.stop()
                            } else {
                                ttsCoordinator.speak(spokenText, language: targetLanguage)
                            }
                        } label: {
                            HStack(spacing: 2) {
                                Image(systemName: speaking ? "speaker.wave.3.fill" : "speaker.wave.2")
                                if targetLanguage.hasPrefix("en") {
                                    Text(ttsAccent.shortLabel)
                                }
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help(speaking ? "Stop Speaking" : "Speak")
                    }

                    if let onCopy {
                        Button(action: onCopy) {
                            Label(
                                isCopyFeedbackActive ? "Copied" : "Copy",
                                systemImage: isCopyFeedbackActive ? "checkmark" : "doc.on.doc"
                            )
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(isCopyFeedbackActive ? .green : nil)
                        .help(copyHelpText)
                        .scaleEffect(!reduceMotion && isCopyPulsing ? 1.08 : 1)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.12), value: isCopyFeedbackActive)
                    }
                }
            }
        }
        .background { InteractiveMarker() }
    }
}

private struct ReasoningChipButton: View {
    let formattedDuration: String
    let reasoningText: String
    @Binding var isPresented: Bool
    let popupPanel: PopupPanel?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @State private var isCopied = false
    @State private var copyResetTask: Task<Void, Never>?

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Text("Thought for \(formattedDuration)s")
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .font(.caption2.weight(.medium))
                .foregroundStyle(isHovered ? .primary : .secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    Capsule()
                        .fill(isHovered ? Color.primary.opacity(0.12) : Color.primary.opacity(0.06))
                )
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        }
        .buttonStyle(.plain)
        .help("Show Thinking Process")
        .background {
            ZStack {
                InteractiveMarker()
                NonActivatingHoverTracking { hovering in
                    isHovered = hovering
                }
            }
        }
        .popover(isPresented: $isPresented) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text("Thinking Process")
                        .font(.subheadline.weight(.semibold))

                    Text("\(formattedDuration)s")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)

                    Spacer()

                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(reasoningText, forType: .string)
                        isCopied = true
                        copyResetTask?.cancel()
                        copyResetTask = Task { @MainActor in
                            try? await Task.sleep(for: .seconds(1.5))
                            guard !Task.isCancelled else { return }
                            isCopied = false
                        }
                    } label: {
                        Label(
                            isCopied ? "Copied" : "Copy",
                            systemImage: isCopied ? "checkmark" : "doc.on.doc"
                        )
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(isCopied ? .green : nil)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                Divider()

                ScrollView {
                    Text(reasoningText)
                        .font(.callout)
                        .lineSpacing(3)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
            }
            .frame(minWidth: 280, idealWidth: 320, maxWidth: 380, minHeight: 90, idealHeight: 180, maxHeight: 280)
            .background { ReasoningPopoverWindowMarker(panel: popupPanel) }
            .onDisappear {
                copyResetTask?.cancel()
                copyResetTask = nil
                isCopied = false
            }
        }
    }
}

private struct ReasoningPopoverWindowMarker: NSViewRepresentable {
    let panel: PopupPanel?

    func makeNSView(context: Context) -> ReasoningPopoverWindowView {
        ReasoningPopoverWindowView(panel: panel)
    }

    func updateNSView(_ nsView: ReasoningPopoverWindowView, context: Context) {}
}

final class ReasoningPopoverWindowView: NSView {
    private weak var panel: PopupPanel?

    init(panel: PopupPanel?) {
        self.panel = panel
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let window { panel?.reasoningPopoverWindows.remove(window) }
        if let newWindow, newWindow !== panel { panel?.reasoningPopoverWindows.add(newWindow) }
        super.viewWillMove(toWindow: newWindow)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
