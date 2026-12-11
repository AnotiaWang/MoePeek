import AppKit
import SwiftUI
import Textual

/// Renders Markdown for a translation result or a rich source. Remote images are never fetched;
/// their placeholder links copy the original URL to the clipboard when clicked. Local attachments
/// captured with the source are drawn inline only when `showsAttachments` is set.
struct MarkdownResultView: View {
    let text: String
    let font: Font
    var attachments: [String: SourceImageAttachment] = [:]
    var showsAttachments = false
    var highlightsEmphasis = false

    private static let dictionaryInlineStyle = InlineStyle.default
        .emphasis(
            .fontWeight(.semibold),
            .foregroundColor(.accentColor),
            .backgroundColor(
                DynamicColor(
                    light: Color.accentColor.opacity(0.12),
                    dark: Color.accentColor.opacity(0.20),
                    highContrastLight: Color.accentColor.opacity(0.18),
                    highContrastDark: Color.accentColor.opacity(0.28)
                )
            )
        )

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(MarkdownSupport.renderingSegments(text).enumerated()), id: \.offset) { _, segment in
                switch segment {
                case .markdown(let markdown):
                    StructuredText(markdown: MarkdownSupport.hardenLineBreaks(markdown))
                        .textual.inlineStyle(highlightsEmphasis ? Self.dictionaryInlineStyle : .default)
                        .textual.textSelection(.enabled)
                        .textual.imageAttachmentLoader(NoRemoteImageLoader())
                case .image(let placeholder):
                    imageSegment(placeholder)
                }
            }
        }
        .font(font)
    }

    @ViewBuilder
    private func imageSegment(_ placeholder: MarkdownImagePlaceholder) -> some View {
        if let id = SourceAttachmentReference.id(from: placeholder.url) {
            if let attachment = attachments[id] {
                if showsAttachments {
                    LocalAttachmentImageView(data: attachment.data, label: id)
                        .padding(.vertical, 2)
                } else {
                    Text(verbatim: "🖼 \(id)")
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(verbatim: "🖼 \(id) · \(String(localized: "Image omitted"))")
                    .foregroundStyle(.secondary)
            }
        } else {
            RemoteImagePlaceholderButton(placeholder: placeholder)
        }
    }
}

private struct RemoteImagePlaceholderButton: View {
    let placeholder: MarkdownImagePlaceholder
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @State private var isCopied = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(placeholder.url.absoluteString, forType: .string)
            isCopied = true
            resetTask?.cancel()
            resetTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { return }
                isCopied = false
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isCopied ? "checkmark" : "link")
                    .font(.caption2)
                Text(isCopied ? String(localized: "Copied URL") : placeholder.label)
                    .underline(isHovered && !isCopied)
            }
            .foregroundStyle(isCopied ? Color.green : Color.accentColor)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(isHovered ? Color.primary.opacity(0.06) : .clear)
            )
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isCopied)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        }
        .buttonStyle(.plain)
        .help("Click to copy image URL")
        .accessibilityLabel(placeholder.label)
        .background {
            ZStack {
                InteractiveMarker()
                NonActivatingHoverTracking { hovering in
                    isHovered = hovering
                }
            }
        }
        .onDisappear {
            resetTask?.cancel()
            resetTask = nil
        }
    }
}

private struct NoRemoteImageLoader: AttachmentLoader {
    struct Blocked: Error {}

    func attachment(for url: URL, text: String, environment: ColorEnvironmentValues) async throws -> AnyAttachment {
        throw Blocked()
    }
}
