import Defaults
import SwiftUI

/// Settings view for reordering enabled translation providers via drag-and-drop.
struct ProviderOrderSettingsView: View {
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    let registry: TranslationProviderRegistry

    @Default(.enabledProviders) private var enabledProviders
    @Default(.providerOrder) private var providerOrder
    @Default(.onDemandProviderIDs) private var onDemandProviderIDs

    /// Enabled providers sorted by the user's preferred order.
    /// Uses `@Default` wrappers so SwiftUI re-renders on changes.
    private var orderedProviders: [any TranslationProvider] {
        let enabled = registry.providers.filter { enabledProviders.contains($0.id) }
        return TranslationProviderRegistry.sorted(enabled, by: providerOrder)
    }

    private var borderColor: Color {
        colorSchemeContrast == .increased ? Color(nsColor: .tertiaryLabelColor) : Color(nsColor: .separatorColor)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Provider Display Order")
                    .font(.headline)

                Text("Drag to reorder. This controls the display order of translation results.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if orderedProviders.isEmpty {
                ContentUnavailableView(
                    "No Providers Enabled",
                    systemImage: "globe",
                    description: Text("Enable at least one provider in the sidebar to configure display order.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(orderedProviders, id: \.id) { provider in
                        HStack(spacing: 10) {
                            Image(systemName: "line.3.horizontal")
                                .foregroundStyle(.tertiary)
                                .font(.callout)
                                .accessibilityHidden(true)

                            ProviderIconView(provider: provider, size: 18)

                            Text(provider.displayName)
                                .font(.body)

                            Spacer()

                            if onDemandProviderIDs.contains(provider.id) {
                                Text("On-demand")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(.quaternary, in: Capsule())
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .onMove { source, destination in
                        moveProviders(from: source, to: destination)
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: colorSchemeContrast == .increased ? 1 : 0.5)
                )
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Helpers

    private func moveProviders(from source: IndexSet, to destination: Int) {
        var ids = orderedProviders.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        providerOrder = ids
    }
}
