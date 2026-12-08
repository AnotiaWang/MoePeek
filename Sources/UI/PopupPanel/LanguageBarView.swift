import Defaults
import KeyboardShortcuts
import SwiftUI

/// Language selection bar with source picker + swap + target picker.
struct LanguageBarView: View {
    @Binding var sourceLanguage: String
    let detectedLanguage: String?
    var detectionConfidence: Double?
    @Binding var targetLanguage: String
    let onSwap: () -> Void
    @Default(.favoriteTargetLanguages) private var favoriteTargetLanguages
    @State private var swapShortcut = SwapLanguagesShortcut.current

    private var swapHelpText: String {
        if let swap = swapShortcut {
            return String(localized: "Swap Languages (\(swap.description))")
        }
        return String(localized: "Swap Languages")
    }

    var body: some View {
        HStack(spacing: 6) {
            // Source language picker
            Picker("Source Language", selection: $sourceLanguage) {
                Text(autoDetectDisplayName).tag("auto")
                ForEach(SupportedLanguages.all, id: \.code) { code, name in
                    Text(name).tag(code)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onSwap) {
                Label("Swap Languages", systemImage: "arrow.left.arrow.right")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(PopupIconButtonStyle())
            .help(swapHelpText)
            .background { InteractiveMarker() }

            // Target language picker
            Picker("Target Language", selection: $targetLanguage) {
                ForEach(
                    SupportedLanguages.targetPickerCodes(
                        favoriteTargetLanguages,
                        selectedTarget: targetLanguage
                    ),
                    id: \.self
                ) { code in
                    Text(Locale.current.localizedString(forIdentifier: code) ?? code).tag(code)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.vertical, 2)
        .background { InteractiveMarker() }
        .onReceive(NotificationCenter.default.publisher(for: SwapLanguagesShortcut.didChangeNotification)) { _ in
            swapShortcut = SwapLanguagesShortcut.current
        }
    }

    /// Shows a "?" when confidence is above the detection threshold (so a language is returned)
    /// but below this display threshold. Derived from the user's detection threshold to stay in sync.
    private var uncertainDisplayThreshold: Double {
        min(Defaults[.detectionConfidenceThreshold] + 0.3, 0.8)
    }

    private var autoDetectDisplayName: String {
        if sourceLanguage == "auto", let lang = detectedLanguage {
            let name = Locale.current.localizedString(forIdentifier: lang) ?? lang
            if let conf = detectionConfidence, conf < uncertainDisplayThreshold {
                return "\(String(localized: "Auto Detect")) (\(name)?)"
            }
            return "\(String(localized: "Auto Detect")) (\(name))"
        }
        return String(localized: "Auto Detect")
    }
}
