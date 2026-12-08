import SwiftUI

/// Simplified view shown when permissions are lost after an app update.
/// Displays permission status cards and auto-closes once all are re-granted.
struct PermissionRecoveryView: View {
    let permissionManager: PermissionManager
    let onAllGranted: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 16) {
                    Spacer(minLength: 8)

                    Image(systemName: "exclamationmark.shield")
                        .font(.system(size: 44))
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)

                    Text("Permissions Need Reauthorization")
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)

                    Text("After updating, macOS may revoke previously granted permissions. Please re-authorize below.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(spacing: 10) {
                        PermissionCardView(
                            icon: "hand.raised",
                            title: "Accessibility",
                            description: "Required for reading selected text",
                            isGranted: permissionManager.isAccessibilityGranted,
                            onOpenSettings: {
                                permissionManager.requestAccessibility()
                                permissionManager.openAccessibilitySettings()
                            }
                        )

                        PermissionCardView(
                            icon: "rectangle.dashed.badge.record",
                            title: "Screen Recording",
                            description: "Required for OCR screenshot translation",
                            isGranted: permissionManager.isScreenRecordingGranted,
                            onOpenSettings: { permissionManager.openScreenRecordingSettings() }
                        )
                    }

                    Spacer(minLength: 8)
                }
                .padding(.horizontal, 24)
                .padding(.top, 28)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
        }
        .frame(width: 420, height: 360)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: permissionManager.allPermissionsGranted)
        .onChange(of: permissionManager.allPermissionsGranted, initial: true) { _, granted in
            if granted {
                onAllGranted()
            }
        }
    }
}
