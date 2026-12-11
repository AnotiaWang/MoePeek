import SwiftUI

/// Pure presentation rules for dictionary-mode headword and pronunciation affordances.
enum DictionaryHeadwordPolicy {
    static let maxSpaceDelimitedLength = 20
    static let maxNonSpaceLength = 7

    private static let nonSpaceLanguages: Set<String> = ["zh", "ja", "th"]

    /// Displays the 24pt headword only for dictionary lookups with a single-line short term.
    static func shouldDisplayHeadword(
        _ headword: String?,
        mode: QueryMode,
        sourceLanguage: String?
    ) -> Bool {
        guard mode == .dictionary, let headword else { return false }
        let trimmed = headword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isNewline) else { return false }
        let limit = usesNonSpaceLimit(trimmed, sourceLanguage: sourceLanguage)
            ? maxNonSpaceLength
            : maxSpaceDelimitedLength
        return trimmed.count <= limit
    }

    /// Shows inline US/UK pronunciation triggers only for English headwords supported by Youdao TTS.
    static func showsEnglishPronunciation(sourceLanguage: String?) -> Bool {
        guard let sourceLanguage else { return false }
        return YoudaoAudioTTSProvider.supports(language: sourceLanguage)
    }

    private static func usesNonSpaceLimit(_ text: String, sourceLanguage: String?) -> Bool {
        if let sourceLanguage {
            let primary = YoudaoAudioTTSProvider.normalizedLanguageCode(sourceLanguage)
            if !primary.isEmpty {
                return nonSpaceLanguages.contains(primary)
            }
        }
        return !text.contains(where: \.isWhitespace) && containsNonSpaceScript(text)
    }

    private static func containsNonSpaceScript(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let value = scalar.value
            return (0x4E00 ... 0x9FFF).contains(value)
                || (0x3400 ... 0x4DBF).contains(value)
                || (0x3040 ... 0x30FF).contains(value)
                || (0x0E00 ... 0x0E7F).contains(value)
        }
    }
}

/// Compact accent-tinted mode badge displayed next to the provider name for dictionary and sentence cards.
struct QueryModeBadge: View {
    let mode: QueryMode

    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var labelKey: LocalizedStringKey? {
        switch mode {
        case .dictionary: "Dict"
        case .sentence: "Study"
        case .translation: nil
        }
    }

    var body: some View {
        if let labelKey {
            let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
            Text(labelKey)
                .font(.system(size: PopupMetrics.minimumReadableFontSize, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(shape.fill(Color.accentColor.opacity(0.12)))
                .overlay {
                    if colorSchemeContrast == .increased {
                        shape
                            .strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 0.5)
                            .allowsHitTesting(false)
                    }
                }
        }
    }
}

/// Dictionary-mode 24pt headword paired with optional inline US/UK pronunciation capsules.
struct DictionaryHeadwordView: View {
    let headword: String
    let sourceLanguage: String?

    @Environment(\.ttsCoordinator) private var ttsCoordinator

    private var trimmedHeadword: String {
        headword.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(trimmedHeadword)
                .font(.system(size: PopupMetrics.dictionaryHeadwordFontSize, weight: .semibold))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            if let ttsCoordinator,
               DictionaryHeadwordPolicy.showsEnglishPronunciation(sourceLanguage: sourceLanguage) {
                HStack(spacing: 4) {
                    PronunciationCapsuleButton(
                        accent: .american,
                        isPlaying: ttsCoordinator.isPlaying(trimmedHeadword, accent: .american)
                    ) {
                        togglePronunciation(.american, in: ttsCoordinator)
                    }

                    PronunciationCapsuleButton(
                        accent: .british,
                        isPlaying: ttsCoordinator.isPlaying(trimmedHeadword, accent: .british)
                    ) {
                        togglePronunciation(.british, in: ttsCoordinator)
                    }
                }
                .layoutPriority(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func togglePronunciation(_ accent: TTSAccent, in tts: TTSCoordinator) {
        if tts.isPlaying(trimmedHeadword, accent: accent) {
            tts.stop()
        } else {
            tts.speak(trimmedHeadword, language: "en", accent: accent)
        }
    }
}

private struct PronunciationCapsuleButton: View {
    let accent: TTSAccent
    let isPlaying: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var labelKey: LocalizedStringKey {
        accent == .american ? "US" : "UK"
    }

    private var helpKey: LocalizedStringKey {
        accent == .american ? "Pronounce (US)" : "Pronounce (UK)"
    }

    private var accessibilityLabelKey: LocalizedStringKey {
        accent == .american ? "Pronounce in American English" : "Pronounce in British English"
    }

    private var fillColor: Color {
        if isPlaying {
            return Color.accentColor.opacity(0.14)
        }
        return isHovered ? Color.primary.opacity(0.12) : Color.primary.opacity(0.06)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: isPlaying ? "speaker.wave.3.fill" : "speaker.wave.2")
                Text(labelKey)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(isPlaying ? Color.accentColor : (isHovered ? .primary : .secondary))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 7)
            .frame(minHeight: PopupMetrics.pronunciationCapsuleMinHeight)
            .background(Capsule().fill(fillColor))
            .contentShape(Capsule())
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isPlaying)
        }
        .buttonStyle(.plain)
        .help(helpKey)
        .accessibilityLabel(accessibilityLabelKey)
        .background {
            ZStack {
                InteractiveMarker()
                NonActivatingHoverTracking { hovering in
                    isHovered = hovering
                }
            }
        }
    }
}
