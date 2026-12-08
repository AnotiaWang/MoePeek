import Defaults
import SwiftUI

/// Manages the ordered shortlist used by target-language pickers.
struct TargetLanguageSettingsView: View {
    @Default(.targetLanguage) private var targetLanguage
    @Default(.favoriteTargetLanguages) private var favoriteTargetLanguages

    private var selectedCodes: [String] {
        SupportedLanguages.normalizedTargetCodes(favoriteTargetLanguages)
    }

    private var availableCodes: [String] {
        SupportedLanguages.codes.filter { !selectedCodes.contains($0) }
    }

    var body: some View {
        Picker("Translate to", selection: targetLanguageSelection) {
            ForEach(
                SupportedLanguages.targetPickerCodes(
                    favoriteTargetLanguages,
                    selectedTarget: targetLanguage
                ),
                id: \.self
            ) { code in
                Text(displayName(for: code)).tag(code)
            }
        }

        DisclosureGroup("Favorite Target Languages") {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(selectedCodes.enumerated()), id: \.element) { index, code in
                    HStack(spacing: 6) {
                        Image(systemName: "line.3.horizontal")
                            .foregroundStyle(.tertiary)
                            .font(.caption)
                            .accessibilityHidden(true)

                        Text(displayName(for: code))

                        Spacer()

                        Button {
                            move(code, by: -1)
                        } label: {
                            Label("Move Up", systemImage: "chevron.up")
                                .labelStyle(.iconOnly)
                                .frame(minWidth: 22, minHeight: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .disabled(index == selectedCodes.startIndex)
                        .help("Move Up")

                        Button {
                            move(code, by: 1)
                        } label: {
                            Label("Move Down", systemImage: "chevron.down")
                                .labelStyle(.iconOnly)
                                .frame(minWidth: 22, minHeight: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .disabled(index == selectedCodes.index(before: selectedCodes.endIndex))
                        .help("Move Down")

                        Button {
                            remove(code)
                        } label: {
                            Label("Remove", systemImage: "minus.circle")
                                .labelStyle(.iconOnly)
                                .frame(minWidth: 22, minHeight: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .disabled(selectedCodes.count == 1)
                        .help("Remove")
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                    .draggable(code) {
                        Text(displayName(for: code))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .dropDestination(for: String.self) { items, _ in
                        guard let sourceCode = items.first,
                              sourceCode != code,
                              let fromIndex = selectedCodes.firstIndex(of: sourceCode),
                              let toIndex = selectedCodes.firstIndex(of: code)
                        else { return false }
                        var updated = selectedCodes
                        let moved = updated.remove(at: fromIndex)
                        updated.insert(moved, at: toIndex)
                        favoriteTargetLanguages = updated
                        return true
                    }
                }

                HStack {
                    Menu("Add Language") {
                        ForEach(availableCodes, id: \.self) { code in
                            Button(displayName(for: code)) {
                                favoriteTargetLanguages = selectedCodes + [code]
                            }
                        }
                    }
                    .disabled(availableCodes.isEmpty)

                    Spacer()
                }
                .padding(.top, 4)

                Text("Choose and drag or reorder the languages shown in target-language menus. Source detection still uses the full language catalog.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
            .padding(.top, 6)
        }
        .onAppear(perform: reconcilePersistedValues)
    }

    private func displayName(for code: String) -> String {
        Locale.current.localizedString(forIdentifier: code) ?? code
    }

    private var targetLanguageSelection: Binding<String> {
        Binding(
            get: {
                SupportedLanguages.resolvedTarget(
                    targetLanguage,
                    favoriteCodes: favoriteTargetLanguages
                )
            },
            set: { targetLanguage = $0 }
        )
    }

    private func move(_ code: String, by offset: Int) {
        var codes = selectedCodes
        guard let sourceIndex = codes.firstIndex(of: code) else { return }
        let destinationIndex = sourceIndex + offset
        guard codes.indices.contains(destinationIndex) else { return }
        codes.swapAt(sourceIndex, destinationIndex)
        favoriteTargetLanguages = codes
    }

    private func remove(_ code: String) {
        let remaining = selectedCodes.filter { $0 != code }
        guard !remaining.isEmpty else { return }
        favoriteTargetLanguages = remaining
        if targetLanguage == code {
            targetLanguage = remaining[0]
        }
    }

    private func reconcilePersistedValues() {
        let normalized = SupportedLanguages.normalizedTargetCodes(favoriteTargetLanguages)
        favoriteTargetLanguages = normalized.isEmpty
            ? SupportedLanguages.defaultTargetCodes
            : normalized
        targetLanguage = SupportedLanguages.resolvedTarget(
            targetLanguage,
            favoriteCodes: favoriteTargetLanguages
        )
    }
}
