import AppKit

// "AXTrustedCheckOptionPrompt" — same value as kAXTrustedCheckOptionPrompt,
// but using a string literal avoids the concurrency warning on the Unmanaged global var.
nonisolated(unsafe) private let axTrustedPromptKey = "AXTrustedCheckOptionPrompt" as CFString

/// Manages Accessibility and Screen Recording permission states with polling.
@MainActor
@Observable
final class PermissionManager: PermissionChecking {
    private(set) var isAccessibilityGranted = false
    private(set) var isScreenRecordingGranted = false
    private var pollTimer: Timer?

    var allPermissionsGranted: Bool {
        isAccessibilityGranted && isScreenRecordingGranted
    }

    init() {
        refreshStatus()
    }

    /// Refresh both permission states immediately from the system.
    func refreshStatus() {
        let accessibility = AXIsProcessTrusted()
        let screenRecording = CGPreflightScreenCaptureAccess()
        if accessibility != isAccessibilityGranted {
            isAccessibilityGranted = accessibility
        }
        if screenRecording != isScreenRecordingGranted {
            isScreenRecordingGranted = screenRecording
        }
        if allPermissionsGranted {
            stopPolling()
        }
    }

    /// Prompt the system accessibility permission dialog.
    func requestAccessibility() {
        let options = [axTrustedPromptKey: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        startPolling()
    }

    /// Prompt the system screen recording permission dialog.
    func requestScreenRecording() {
        CGRequestScreenCaptureAccess()
        startPolling()
    }

    /// Open System Settings > Accessibility.
    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        startPolling()
    }

    /// Open System Settings > Screen Recording.
    func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
        startPolling()
    }

    /// Start polling permissions every 1.5 seconds.
    func startPolling() {
        guard pollTimer == nil else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshStatus()
            }
        }
    }

    func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }
}

@MainActor
protocol PermissionChecking: AnyObject {
    var isAccessibilityGranted: Bool { get }
    var isScreenRecordingGranted: Bool { get }
}
