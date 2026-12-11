import Defaults
import SwiftUI

/// Settings view for TTS configuration: service selection, playback, and testing.
struct TTSSettingsView: View {
    private static let rateRange: ClosedRange<Double> = 0.1 ... 2.0

    private enum AutoPlayMode: Hashable {
        case off
        case source
        case target
    }

    let registry: TTSProviderRegistry
    let translationRegistry: TranslationProviderRegistry
    let coordinator: TTSCoordinator

    @Default(.ttsProvider) private var selectedProviderID
    @Default(.ttsAccent) private var accent
    @Default(.ttsSpeechRate) private var speechRate
    @Default(.ttsAutoPlaySource) private var autoPlaySource
    @Default(.ttsAutoPlayTarget) private var autoPlayTarget
    @Default(.ttsAutoPlayWordAudio) private var autoPlayWordAudio
    @Default(.ttsAutoPlayTargetProvider) private var autoPlayTargetProvider
    @Default(.ttsLanguageRates) private var languageRates

    @State private var isLanguageRatesExpanded = false
    @State private var testText = "Hello, 你好世界"
    @State private var testLanguage = "en"

    private var clampedSpeechRate: Binding<Double> {
        Binding(
            get: { Self.clampedRate(speechRate) },
            set: { speechRate = Self.clampedRate($0) }
        )
    }

    private var autoPlayMode: Binding<AutoPlayMode> {
        Binding(
            get: {
                if autoPlaySource { return .source }
                if autoPlayTarget { return .target }
                return .off
            },
            set: { mode in
                switch mode {
                case .off:
                    autoPlaySource = false
                    autoPlayTarget = false
                case .source:
                    autoPlaySource = true
                    autoPlayTarget = false
                case .target:
                    autoPlaySource = false
                    autoPlayTarget = true
                }
            }
        )
    }

    var body: some View {
        Form {
            // MARK: - Service Selection

            Section("Service") {
                Picker("TTS Service", selection: $selectedProviderID) {
                    ForEach(registry.providers, id: \.id) { provider in
                        Label(provider.displayName, systemImage: provider.iconSystemName)
                            .tag(provider.id)
                    }
                }

                registry.activeProvider.makeSettingsView()
            }

            // MARK: - Playback

            Section("Playback") {
                Picker("English Accent", selection: $accent) {
                    ForEach(TTSAccent.allCases, id: \.self) { accent in
                        Text(accent.displayName).tag(accent)
                    }
                }

                LabeledContent("Default Speech Rate") {
                    HStack(spacing: 8) {
                        Slider(value: clampedSpeechRate, in: Self.rateRange, step: 0.05) {
                            Text("Default Speech Rate")
                        }
                        .labelsHidden()

                        HStack(spacing: 2) {
                            TextField(
                                "",
                                value: clampedSpeechRate,
                                format: .number.precision(.fractionLength(0 ... 2))
                            )
                            .labelsHidden()
                            .monospacedDigit()
                            .frame(width: 48)
                            .multilineTextAlignment(.trailing)
                            Text("×")
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Picker("Auto-Play", selection: autoPlayMode) {
                    Text("Off").tag(AutoPlayMode.off)
                    Text("Source Text").tag(AutoPlayMode.source)
                    Text("Translation Result").tag(AutoPlayMode.target)
                }

                if autoPlayTarget {
                    Picker("Auto-Play Provider", selection: $autoPlayTargetProvider) {
                        Text("First completed").tag("first")
                        ForEach(translationRegistry.providers, id: \.id) { provider in
                            Text(provider.displayName).tag(provider.id)
                        }
                    }
                }

                Toggle(isOn: $autoPlayWordAudio) {
                    Text("Auto-pronounce English words in Dictionary mode")
                    Text("Automatically plays word audio when looking up a single English word. Disabled when Auto-Play Source Text is active.")
                }
                .disabled(autoPlaySource)

                DisclosureGroup("Per-Language Rate", isExpanded: $isLanguageRatesExpanded) {
                    ForEach(SupportedLanguages.all, id: \.code) { lang in
                        let hasOverride = languageRates[lang.code] != nil
                        HStack(spacing: 8) {
                            Text(lang.name)
                                .frame(width: 96, alignment: .leading)
                                .lineLimit(1)

                            Slider(
                                value: languageRateBinding(for: lang.code),
                                in: Self.rateRange,
                                step: 0.05
                            ) {
                                Text(lang.name)
                            }
                            .labelsHidden()

                            HStack(spacing: 2) {
                                TextField(
                                    "",
                                    value: languageRateBinding(for: lang.code),
                                    format: .number.precision(.fractionLength(0 ... 2))
                                )
                                .labelsHidden()
                                .monospacedDigit()
                                .frame(width: 48)
                                .multilineTextAlignment(.trailing)
                                Text("×")
                                    .foregroundStyle(.secondary)
                            }

                            Button {
                                languageRates.removeValue(forKey: lang.code)
                            } label: {
                                Label("Reset to default rate", systemImage: "xmark.circle.fill")
                                    .labelStyle(.iconOnly)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Reset to default rate")
                            .opacity(hasOverride ? 1 : 0)
                            .disabled(!hasOverride)
                            .accessibilityHidden(!hasOverride)
                        }
                    }
                }
            }

            // MARK: - Test

            Section("Test") {
                TextField("Test Text", text: $testText, axis: .vertical)
                    .lineLimit(1 ... 3)

                Picker("Language", selection: $testLanguage) {
                    ForEach(SupportedLanguages.all, id: \.code) { lang in
                        Text(lang.name).tag(lang.code)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        if coordinator.isPlaying {
                            Button {
                                coordinator.stop()
                            } label: {
                                Label("Stop", systemImage: "stop.fill")
                            }
                            .controlSize(.regular)

                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Button {
                                coordinator.speak(testText, language: testLanguage)
                            } label: {
                                Label("Play Test", systemImage: "play.fill")
                            }
                            .controlSize(.regular)
                            .disabled(testText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }

                    if case let .error(message) = coordinator.playbackState {
                        Label(message, systemImage: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private static func clampedRate(_ value: Double) -> Double {
        let clamped = min(max(value, rateRange.lowerBound), rateRange.upperBound)
        return (clamped * 100).rounded() / 100
    }

    private func languageRateBinding(for code: String) -> Binding<Double> {
        Binding(
            get: { Self.clampedRate(languageRates[code] ?? speechRate) },
            set: { languageRates[code] = Self.clampedRate($0) }
        )
    }
}
