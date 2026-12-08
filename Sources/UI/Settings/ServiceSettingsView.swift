import Defaults
import SwiftUI

/// Settings view for translation providers — left-right split layout with integrated Display Order.
struct ServiceSettingsView: View {
    private enum SidebarSelection: Hashable {
        case order
        case provider(String)
    }

    let registry: TranslationProviderRegistry
    var openDisplayOrderOnAppear: Bool = false

    @Default(.enabledProviders) private var enabledProviders
    @Default(.onDemandProviderIDs) private var onDemandProviderIDs
    @State private var selection: SidebarSelection?
    @State private var showingAddSheet = false
    @State private var providerToDelete: (any TranslationProvider)?

    private var selectedProviderID: String? {
        if case let .provider(id) = selection { return id }
        return nil
    }

    private var selectedProviderIDBinding: Binding<String?> {
        Binding(
            get: { selectedProviderID },
            set: { newID in
                if let newID {
                    selection = .provider(newID)
                }
            }
        )
    }

    var body: some View {
        HSplitView {
            providerList
                .frame(minWidth: 205, idealWidth: 220, maxWidth: 250)

            providerDetail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            if selection == nil {
                if openDisplayOrderOnAppear {
                    selection = .order
                } else if let firstID = registry.providers.first?.id {
                    selection = .provider(firstID)
                }
            }
        }
        .sheet(isPresented: $showingAddSheet) {
            AddCustomProviderSheet(registry: registry, selectedProviderID: selectedProviderIDBinding)
        }
        .alert(
            "Delete Provider",
            isPresented: Binding(
                get: { providerToDelete != nil },
                set: { if !$0 { providerToDelete = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) { providerToDelete = nil }
            Button("Delete", role: .destructive) { deleteProvider() }
        } message: {
            if let provider = providerToDelete {
                Text("Are you sure you want to delete \"\(provider.displayName)\"? This will remove all its settings.")
            }
        }
    }

    // MARK: - Provider List

    @ViewBuilder
    private var providerList: some View {
        List(selection: $selection) {
            Section {
                Label("Display Order", systemImage: "list.number")
                    .font(.callout)
                    .tag(SidebarSelection.order)
            }

            ForEach(registry.groupedProviders, id: \.category) { group in
                Section(group.category.displayName) {
                    ForEach(group.providers, id: \.id) { provider in
                        providerRow(provider)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .onDeleteCommand {
            requestDeleteSelectedProvider()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                HStack(spacing: 0) {
                    Button {
                        showingAddSheet = true
                    } label: {
                        Label("Add Custom Provider", systemImage: "plus")
                            .labelStyle(.iconOnly)
                            .frame(width: 28, height: 24)
                            .contentShape(Rectangle())
                    }
                    .help(String(localized: "Add Custom Provider"))

                    Divider()
                        .frame(height: 14)

                    Button {
                        requestDeleteSelectedProvider()
                    } label: {
                        Label("Delete Provider", systemImage: "minus")
                            .labelStyle(.iconOnly)
                            .frame(width: 28, height: 24)
                            .contentShape(Rectangle())
                    }
                    .disabled(!isSelectedProviderDeletable)
                    .help(String(localized: "Delete Provider"))

                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(.bar)
            }
        }
    }

    @ViewBuilder
    private func providerRow(_ provider: any TranslationProvider) -> some View {
        let isEnabled = enabledProviders.contains(provider.id)
        let needsConfiguration = isEnabled && !provider.isConfigured
        let showsConfiguredDot = provider.isConfigured
            && (provider.category == .llm || provider.category == .traditional || provider.category == .custom)

        HStack(spacing: 6) {
            ProviderIconView(provider: provider, size: 16)

            Text(provider.displayName)
                .font(.callout)
                .lineLimit(1)

            if needsConfiguration {
                Circle()
                    .fill(.orange)
                    .frame(width: 6, height: 6)
                    .help(String(localized: "Configuration required"))
                    .accessibilityLabel(Text("Configuration required"))
            } else if showsConfiguredDot {
                Circle()
                    .fill(.green.opacity(0.85))
                    .frame(width: 6, height: 6)
                    .help(String(localized: "Configured"))
                    .accessibilityLabel(Text("Configured"))
            }

            Spacer(minLength: 4)

            Toggle("Enable \(provider.displayName)", isOn: providerEnabledBinding(for: provider.id))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
        }
        .tag(SidebarSelection.provider(provider.id))
        .contentShape(Rectangle())
        .contextMenu {
            if provider.isDeletable {
                Button("Delete", role: .destructive) {
                    providerToDelete = provider
                }
            }
        }
    }

    // MARK: - Provider Detail

    @ViewBuilder
    private var providerDetail: some View {
        switch selection {
        case .order:
            ProviderOrderSettingsView(registry: registry)
        case let .provider(id):
            if let provider = registry.provider(withID: id) {
                let isEnabled = enabledProviders.contains(id)
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            ProviderIconView(provider: provider, size: 20)
                            Text(provider.displayName)
                                .font(.headline)
                            if !isEnabled {
                                Text("Disabled")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(.quaternary, in: Capsule())
                            } else if !provider.isConfigured {
                                Text("Configuration required")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.orange.opacity(0.14), in: Capsule())
                            }
                            Spacer()
                        }

                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Translate automatically")
                                    .font(.subheadline.weight(.medium))
                                Text(isEnabled
                                    ? String(localized: "Starts this provider automatically for every new request. Turn it off to translate only from the result card.")
                                    : String(localized: "Enable this provider in the sidebar to use it for translations."))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Toggle("Translate automatically", isOn: providerAutoTranslateBinding(for: id))
                                .labelsHidden()
                                .disabled(!isEnabled)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)

                    Divider()

                    provider.makeSettingsView()
                        .id(id)
                }
            } else {
                emptySelectionView
            }
        case nil:
            emptySelectionView
        }
    }

    private var emptySelectionView: some View {
        ContentUnavailableView(
            "Select a provider",
            systemImage: "globe",
            description: Text("Choose a provider from the list to configure it.")
        )
    }

    // MARK: - Helpers

    private var isSelectedProviderDeletable: Bool {
        guard let id = selectedProviderID,
              let provider = registry.provider(withID: id)
        else { return false }
        return provider.isDeletable
    }

    private func requestDeleteSelectedProvider() {
        if let id = selectedProviderID,
           let provider = registry.provider(withID: id),
           provider.isDeletable
        {
            providerToDelete = provider
        }
    }

    private func providerEnabledBinding(for id: String) -> Binding<Bool> {
        Binding(
            get: { enabledProviders.contains(id) },
            set: { isEnabled in
                if isEnabled {
                    enabledProviders.insert(id)
                    if !Defaults[.providerOrder].contains(id) {
                        Defaults[.providerOrder].append(id)
                    }
                } else {
                    enabledProviders.remove(id)
                    Defaults[.providerOrder].removeAll { $0 == id }
                }
            }
        )
    }

    private func providerAutoTranslateBinding(for id: String) -> Binding<Bool> {
        Binding(
            get: { !onDemandProviderIDs.contains(id) },
            set: { translatesAutomatically in
                if translatesAutomatically {
                    onDemandProviderIDs.remove(id)
                } else {
                    onDemandProviderIDs.insert(id)
                }
            }
        )
    }

    private func deleteProvider() {
        guard let provider = providerToDelete else { return }
        let deletedID = provider.id
        providerToDelete = nil
        if selectedProviderID == deletedID {
            if let fallbackID = registry.providers.first(where: { $0.id != deletedID })?.id {
                selection = .provider(fallbackID)
            } else {
                selection = .order
            }
        }
        registry.removeCustomProvider(id: deletedID)
    }
}
