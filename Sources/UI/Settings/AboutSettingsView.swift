import SwiftUI

struct AboutSettingsView: View {
    let updaterController: UpdaterController?

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }

    private var buildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }

    var body: some View {
        VStack(spacing: 12) {
            Spacer()

            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 96, height: 96)
                .accessibilityHidden(true)

            Text("MoePeek")
                .font(.title.bold())

            Text("Version \(appVersion) (\(buildNumber))")
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

            VStack(spacing: 4) {
                Text("Copyright © 2025-2026 MoePeek. All rights reserved.")
                Text("Licensed under AGPL-3.0")
            }
            .font(.caption)
            .foregroundStyle(.tertiary)

            if let updaterController {
                @Bindable var updater = updaterController

                VStack(spacing: 12) {
                    Divider()

                    Button("Check for Updates…") {
                        updater.checkForUpdates()
                    }
                    .disabled(!updater.canCheckForUpdates)

                    Toggle("Automatically check for updates", isOn: $updater.automaticallyChecksForUpdates)
                }
                .frame(maxWidth: 360)
                .padding(.top, 4)
            }

            Spacer()

            HStack(spacing: 20) {
                if let issuesURL = URL(string: "https://github.com/cosZone/MoePeek/issues") {
                    Link(destination: issuesURL) {
                        Label("Issue Feedback", systemImage: "ladybug")
                    }
                }

                if let discussionsURL = URL(string: "https://github.com/cosZone/MoePeek/discussions") {
                    Link(destination: discussionsURL) {
                        Label("Community Discussions", systemImage: "bubble.left.and.bubble.right")
                    }
                }
            }
            .font(.callout)
            .padding(.bottom, 20)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
