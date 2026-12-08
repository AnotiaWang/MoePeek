import AppKit
import SwiftUI

// Toast written after tinycast's HUD recipe (Tinycast/Core/HUD): one borderless never-key
// panel, reused rather than stacked, SwiftUI pill sized by `fittingSize`, window-level fades.

/// Borderless panel for a transient readout: never key, never clickable.
final class CopyToastPanel: NSPanel {
    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        // Suppresses AppKit's own window animation; fadeIn/fadeOut replace it.
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// How the toast arrives and leaves: the window fades, on one duration pair.
private extension NSWindow {
    /// Fades the whole window — shadow included. `order` runs while the window is still invisible.
    func toastFadeIn(duration: TimeInterval, order: () -> Void) {
        if duration <= 0 {
            alphaValue = 1
            order()
            return
        }
        alphaValue = 0
        order()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }
    }

    /// Safe to interrupt: the handler checks opacity before hiding, so a re-shown toast is rescued.
    func toastFadeOut(duration: TimeInterval) {
        if duration <= 0 {
            alphaValue = 0
            orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.alphaValue == 0 else { return }
                self.orderOut(nil)
            }
        }
    }

    /// Snaps back to full opacity, replacing any running fade on the same key path.
    func toastCancelFade() {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            animator().alphaValue = 1
        }
    }
}

/// The message pill. The glyph trails the message and is the tone: the message says what
/// happened, the icon only says how it went.
private struct MessagePillView: View {
    let message: String
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var usesNativeLiquidGlass: Bool {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !reduceTransparency {
            return true
        }
        #endif
        return false
    }

    private var borderColor: Color {
        if colorSchemeContrast == .increased {
            return Color.primary.opacity(0.4)
        }
        return colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.10)
    }

    private var borderWidth: CGFloat {
        colorSchemeContrast == .increased ? 1 : 0.5
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(message)
                .font(.callout.weight(.medium))
                .foregroundStyle(Color.primary)
                .lineLimit(1)
            Image(systemName: "checkmark.circle.fill")
                .font(.body)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.green)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .fixedSize()
        .background {
            if reduceTransparency {
                Color(nsColor: .windowBackgroundColor)
            }
        }
        .clipShape(Capsule())
        .overlay {
            if !usesNativeLiquidGlass || colorSchemeContrast == .increased {
                Capsule()
                    .strokeBorder(borderColor, lineWidth: borderWidth)
            }
        }
    }
}

/// One panel at a time, replace rather than stack, fade in, dwell, fade away.
@MainActor
final class CopyToastController {
    private var panel: CopyToastPanel?
    private var dismissal: Task<Void, Never>?

    private let dwell: TimeInterval = 1.6
    private let enterDuration: TimeInterval = 0.18
    private let exitDuration: TimeInterval = 0.12
    /// Where the panel sits above the bottom of the visible frame.
    private let edgeInset: CGFloat = 48

    /// Replaces whatever is up; the pill tracks its message via SwiftUI measurement.
    func show(message: String) {
        let panel = self.panel ?? CopyToastPanel()
        self.panel = panel
        let host = NSHostingView(rootView: MessagePillView(message: message))
        // Never size from `host.frame` after attaching: AppKit resets it to the window's
        // content rect, zero on a fresh panel, and a zero-width window "centers" with its
        // leading edge on the midline.
        let content = host.fittingSize
        host.setFrameSize(content)
        panel.setContentSize(content)
        panel.contentView = makeBackdropView(wrapping: host, size: content)
        place(panel)

        let effectiveEnterDuration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : enterDuration
        // A panel already on screen may be mid-fade; bring it back rather than starting over.
        if panel.isVisible {
            panel.toastCancelFade()
        } else {
            panel.toastFadeIn(duration: effectiveEnterDuration) { panel.orderFrontRegardless() }
        }
        announceForVoiceOver(message)
        scheduleDismissal()
    }

    private func makeBackdropView(wrapping host: NSView, size: CGSize) -> NSView {
        let bounds = NSRect(origin: .zero, size: size)
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        let radius = size.height / 2

        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            let glassView = NSGlassEffectView(frame: bounds)
            glassView.style = .regular
            glassView.cornerRadius = radius
            glassView.contentView = host
            return glassView
        }
        #endif

        let effectView = NSVisualEffectView(frame: bounds)
        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.isEmphasized = false
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = radius
        effectView.layer?.cornerCurve = .continuous
        effectView.layer?.masksToBounds = true
        effectView.addSubview(host)
        return effectView
    }

    private func announceForVoiceOver(_ message: String) {
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )
    }

    private func scheduleDismissal() {
        dismissal?.cancel()
        let dwellDuration = dwell
        dismissal = Task { [weak self] in
            try? await Task.sleep(for: .seconds(dwellDuration))
            guard !Task.isCancelled, let self else { return }
            let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : self.exitDuration
            self.panel?.toastFadeOut(duration: duration)
        }
    }

    private func place(_ panel: NSPanel) {
        let mouseLocation = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        else { return }
        let visible = screen.visibleFrame
        panel.setFrameOrigin(
            NSPoint(x: visible.midX - panel.frame.width / 2, y: visible.minY + edgeInset))
    }
}
