import SwiftUI

struct SettingsView: View {
    let selectionModel: SettingsSelectionModel
    let registry: TranslationProviderRegistry
    let ttsRegistry: TTSProviderRegistry
    let ttsCoordinator: TTSCoordinator
    let updaterController: UpdaterController?

    var body: some View {
        Group {
            switch selectionModel.selectedPane {
            case .general:
                GeneralSettingsView()
            case .services:
                ServiceSettingsView(
                    registry: registry,
                    openDisplayOrderOnAppear: selectionModel.openProviderOrderOnAppear
                )
            case .audio:
                TTSSettingsView(
                    registry: ttsRegistry,
                    translationRegistry: registry,
                    coordinator: ttsCoordinator
                )
            case .excludedApps:
                ExcludedAppsSettingsView()
            case .about:
                AboutSettingsView(updaterController: updaterController)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
