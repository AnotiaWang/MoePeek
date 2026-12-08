import SwiftUI

/// A reusable card showing permission status with an action button.
struct PermissionCardView: View {
    let icon: String
    let title: LocalizedStringKey
    let description: LocalizedStringKey
    let isGranted: Bool
    let onOpenSettings: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var isHighContrast: Bool {
        colorSchemeContrast == .increased
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: 32)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()

            if isGranted {
                Text("Granted")
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(.green)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        .green.opacity(isHighContrast ? 0.18 : 0.1),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                isHighContrast ? .green.opacity(0.6) : .clear,
                                lineWidth: 1
                            )
                    )
            } else {
                Button("Open System Settings…") {
                    onOpenSettings()
                }
                .controlSize(.small)
            }
        }
        .padding(12)
        .background(
            .quaternary.opacity(isHighContrast ? 0.7 : 0.5),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    isHighContrast ? Color.primary.opacity(0.35) : Color.clear,
                    lineWidth: 1
                )
        )
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: isGranted)
    }
}
