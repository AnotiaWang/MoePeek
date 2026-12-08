import AppKit
import Defaults
import SwiftUI
import UniformTypeIdentifiers

struct ExcludedAppsSettingsView: View {
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    @Default(.excludedAppBundleIDs) private var excludedAppBundleIDs

    @State private var resolvedExcludedApps: [AppInfo] = []
    @State private var selectedBundleID: String?

    private var borderColor: Color {
        colorSchemeContrast == .increased ? Color(nsColor: .tertiaryLabelColor) : Color(nsColor: .separatorColor)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Apps in the blocklist will not trigger automatic text selection detection.")
                .font(.callout)
                .foregroundStyle(.secondary)

            Group {
                if resolvedExcludedApps.isEmpty {
                    ContentUnavailableView(
                        "No Excluded Apps",
                        systemImage: "app.dashed",
                        description: Text("Click + below to add applications where automatic text selection should be disabled.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(selection: $selectedBundleID) {
                        ForEach(resolvedExcludedApps, id: \.bundleID) { app in
                            HStack(spacing: 10) {
                                if let icon = app.icon {
                                    Image(nsImage: icon)
                                        .resizable()
                                        .interpolation(.high)
                                        .frame(width: 22, height: 22)
                                } else {
                                    Image(systemName: "app.dashed")
                                        .font(.title3)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 22, height: 22)
                                }

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(app.name)
                                        .lineLimit(1)
                                    if app.name != app.bundleID {
                                        Text(app.bundleID)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                            .tag(app.bundleID)
                            .contextMenu {
                                Button("Remove", role: .destructive) {
                                    remove(app.bundleID)
                                }
                            }
                        }
                    }
                    .listStyle(.inset(alternatesRowBackgrounds: true))
                    .onDeleteCommand {
                        removeSelected()
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    Divider()
                    HStack(spacing: 0) {
                        Button(action: addApp) {
                            Label("Add Application", systemImage: "plus")
                                .labelStyle(.iconOnly)
                                .frame(width: 28, height: 24)
                                .contentShape(Rectangle())
                        }
                        .help("Add Application")

                        Divider()
                            .frame(height: 14)

                        Button(action: removeSelected) {
                            Label("Remove Selected Application", systemImage: "minus")
                                .labelStyle(.iconOnly)
                                .frame(width: 28, height: 24)
                                .contentShape(Rectangle())
                        }
                        .disabled(selectedBundleID == nil)
                        .help("Remove Selected Application")

                        Spacer()
                    }
                    .buttonStyle(.borderless)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(.bar)
                }
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: colorSchemeContrast == .increased ? 1 : 0.5)
            )
        }
        .padding(20)
        .onChange(of: excludedAppBundleIDs, initial: true) { _, newValue in
            resolvedExcludedApps = newValue.sorted().map { AppInfo.resolve($0) }
            if let id = selectedBundleID, !newValue.contains(id) {
                selectedBundleID = nil
            }
        }
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Add")

        let handleResult: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            for url in panel.urls {
                if let bundle = Bundle(url: url),
                   let bundleID = bundle.bundleIdentifier {
                    excludedAppBundleIDs.insert(bundleID)
                }
            }
        }

        if let hostWindow = NSApp.keyWindow {
            panel.beginSheetModal(for: hostWindow, completionHandler: handleResult)
        } else {
            handleResult(panel.runModal())
        }
    }

    private func removeSelected() {
        guard let bundleID = selectedBundleID else { return }
        remove(bundleID)
    }

    private func remove(_ bundleID: String) {
        excludedAppBundleIDs.remove(bundleID)
        if selectedBundleID == bundleID {
            selectedBundleID = nil
        }
    }
}

// MARK: - App Info Resolution

private struct AppInfo {
    let bundleID: String
    let name: String
    let icon: NSImage?

    static func resolve(_ bundleID: String) -> AppInfo {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let name = FileManager.default.displayName(atPath: url.path)
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            return AppInfo(bundleID: bundleID, name: name, icon: icon)
        }
        return AppInfo(bundleID: bundleID, name: bundleID, icon: nil)
    }
}
