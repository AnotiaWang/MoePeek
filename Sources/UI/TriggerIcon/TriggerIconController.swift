import AppKit
import Defaults

// MARK: - TriggerTrackingView

/// A circular icon view with mouse tracking for hover/press feedback and VoiceOver button semantics.
@MainActor
final class TriggerTrackingView: NSView {
    var onMouseEntered: (() -> Void)?
    var onMouseExited: (() -> Void)?
    var onMouseDown: (() -> Void)?

    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        discardCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        effectiveAppearance.performAsCurrentDrawingAppearance {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            let strokeWidth: CGFloat = increaseContrast ? 1.0 : 0.5
            let inset = strokeWidth / 2 + 0.5
            let rect = bounds.insetBy(dx: inset, dy: inset)

            // Fallback opaque circle when Reduce Transparency is enabled.
            if reduceTransparency {
                ctx.setFillColor(NSColor.windowBackgroundColor.cgColor)
                ctx.fillEllipse(in: rect)
            }

            // Interactive hover / press highlight overlay.
            if isPressed {
                ctx.setFillColor(NSColor.labelColor.withAlphaComponent(0.14).cgColor)
                ctx.fillEllipse(in: rect)
            } else if isHovered {
                ctx.setFillColor(NSColor.labelColor.withAlphaComponent(0.08).cgColor)
                ctx.fillEllipse(in: rect)
            }

            // Adaptive hairline border (or high-contrast ring).
            let usesNativeGlass: Bool = {
                #if compiler(>=6.2)
                if #available(macOS 26.0, *), !reduceTransparency {
                    return true
                }
                #endif
                return false
            }()

            if !usesNativeGlass || increaseContrast {
                let borderColor: NSColor
                if increaseContrast {
                    borderColor = NSColor.labelColor.withAlphaComponent(0.42)
                } else if effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                    borderColor = NSColor.white.withAlphaComponent(0.18)
                } else {
                    borderColor = NSColor.black.withAlphaComponent(0.12)
                }
                ctx.setStrokeColor(borderColor.cgColor)
                ctx.setLineWidth(strokeWidth)
                ctx.strokeEllipse(in: rect)
            }

            // SF Symbol icon
            let sizeConfig = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            let symbolColor: NSColor = isHovered ? .controlAccentColor : .labelColor
            let colorConfig = NSImage.SymbolConfiguration(hierarchicalColor: symbolColor)
            if let image = NSImage(
                systemSymbolName: "character.bubble",
                accessibilityDescription: String(localized: "Translate Selection")
            )?.withSymbolConfiguration(sizeConfig.applying(colorConfig)) {
                let imageSize = image.size
                let imageRect = NSRect(
                    x: (bounds.width - imageSize.width) / 2,
                    y: (bounds.height - imageSize.height) / 2,
                    width: imageSize.width,
                    height: imageSize.height
                )
                image.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            }
        }
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateInteractionVisuals()
        onMouseEntered?()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        updateInteractionVisuals()
        onMouseExited?()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        updateInteractionVisuals()
        onMouseDown?()
    }

    override func mouseUp(with event: NSEvent) {
        isPressed = false
        updateInteractionVisuals()
    }

    private func updateInteractionVisuals() {
        needsDisplay = true
        guard let layer else { return }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            layer.transform = CATransform3DIdentity
            return
        }
        let scale: CGFloat = isPressed ? 0.94 : (isHovered ? 1.05 : 1.0)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        var transform = CATransform3DMakeTranslation(center.x, center.y, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        transform = CATransform3DTranslate(transform, -center.x, -center.y, 0)
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.12)
        layer.transform = transform
        CATransaction.commit()
    }

    // MARK: - NSAccessibilityButton

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityLabel() -> String? {
        String(localized: "Translate Selection")
    }

    override func accessibilityPerformPress() -> Bool {
        onMouseDown?()
        return true
    }
}

// MARK: - TriggerIconController

/// Manages the trigger icon lifecycle: show near cursor, hover/click to translate, auto-dismiss.
@MainActor
final class TriggerIconController {
    var onTranslateRequested: ((String) -> Void)?
    var onDismissed: (() -> Void)?

    private var panel: TriggerIconPanel?
    private var trackingView: TriggerTrackingView?
    private var currentText: String = ""
    private var hoverTimer: Timer?
    private var autoDismissTimer: Timer?

    /// Show the trigger icon near the given screen point.
    /// If already visible, silently replace without triggering suppress.
    func show(text: String, near point: CGPoint) {
        // Silently close any existing icon (no dismiss callback)
        dismissSilently()

        currentText = text

        let panel = TriggerIconPanel()
        let size = TriggerIconPanel.size
        let frame = NSRect(x: 0, y: 0, width: size, height: size)
        let trackingView = TriggerTrackingView(frame: frame)

        let activationMode = Defaults[.triggerActivationMode]

        trackingView.onMouseEntered = { [weak self] in
            guard let self else { return }
            switch activationMode {
            case .hover:
                self.startHoverTimer()
            case .click:
                // Pause auto-dismiss while cursor is over the icon so the user has time to click.
                self.cancelAutoDismissTimer()
            }
        }
        trackingView.onMouseExited = { [weak self] in
            guard let self else { return }
            switch activationMode {
            case .hover:
                self.cancelHoverTimer()
            case .click:
                // In click mode, mouseEntered paused auto-dismiss; restart it on exit
                // so the icon eventually disappears if the user never clicks.
                self.startAutoDismissTimer()
            }
        }
        trackingView.onMouseDown = { [weak self] in
            self?.triggerTranslation()
        }

        panel.contentView = makeBackdropView(wrapping: trackingView, frame: frame)

        // Position: offset to the right and below the cursor, flipping inside visible bounds.
        let origin = Self.panelOrigin(
            near: point,
            size: size,
            visibleFrame: (NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main)?.visibleFrame
        )
        panel.setFrame(NSRect(origin: origin, size: NSSize(width: size, height: size)), display: true)

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.alphaValue = 1
            panel.orderFront(nil)
        } else {
            panel.alphaValue = 0
            panel.orderFront(nil)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.15
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        }

        self.panel = panel
        self.trackingView = trackingView

        startAutoDismissTimer()
    }

    static func panelOrigin(near point: CGPoint, size: CGFloat, visibleFrame: NSRect?) -> NSPoint {
        let offset: CGFloat = 8
        let edgePadding: CGFloat = 8
        var x = point.x + offset
        var y = point.y - offset - size

        if let visibleFrame {
            if x + size + edgePadding > visibleFrame.maxX {
                x = point.x - size - offset
            }
            if x < visibleFrame.minX + edgePadding {
                x = visibleFrame.minX + edgePadding
            }
            if y < visibleFrame.minY + edgePadding {
                y = point.y + offset
            }
            if y + size + edgePadding > visibleFrame.maxY {
                y = visibleFrame.maxY - size - edgePadding
            }
        }

        return NSPoint(x: x, y: y)
    }

    /// Dismiss the icon with fade-out and notify via onDismissed.
    func dismiss() {
        guard let panel else { return }
        cancelAllTimers()

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.contentView = nil
            panel.close()
            cleanup()
            onDismissed?()
            return
        }

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self, weak panel] in
            Task { @MainActor in
                guard let panel else { return }
                panel.contentView = nil
                panel.close()
                // Guard against a newer `show()` that replaced `self.panel` during the fade.
                guard let self, self.panel === panel else { return }
                self.cleanup()
                self.onDismissed?()
            }
        })
    }

    /// Dismiss silently — used when replacing with a new icon. Does NOT trigger onDismissed.
    func dismissSilently() {
        guard let panel else { return }
        cancelAllTimers()
        panel.contentView = nil
        panel.close()
        cleanup()
    }

    private func makeBackdropView(wrapping trackingView: TriggerTrackingView, frame: NSRect) -> NSView {
        trackingView.autoresizingMask = [.width, .height]

        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            let glassView = NSGlassEffectView(frame: frame)
            glassView.style = .regular
            glassView.cornerRadius = frame.width / 2
            glassView.contentView = trackingView
            return glassView
        }
        #endif

        let effectView = NSVisualEffectView(frame: frame)
        effectView.material = .popover
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = frame.width / 2
        effectView.layer?.cornerCurve = .continuous
        effectView.layer?.masksToBounds = true
        effectView.addSubview(trackingView)
        return effectView
    }

    private func cleanup() {
        panel = nil
        trackingView = nil
        currentText = ""
    }

    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    // MARK: - Timers

    private func startHoverTimer() {
        cancelHoverTimer()
        cancelAutoDismissTimer()
        hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.triggerTranslation()
            }
        }
    }

    private func cancelHoverTimer() {
        hoverTimer?.invalidate()
        hoverTimer = nil
    }

    private func startAutoDismissTimer() {
        cancelAutoDismissTimer()
        autoDismissTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.dismiss()
            }
        }
    }

    private func cancelAutoDismissTimer() {
        autoDismissTimer?.invalidate()
        autoDismissTimer = nil
    }

    private func cancelAllTimers() {
        cancelHoverTimer()
        cancelAutoDismissTimer()
    }

    private func triggerTranslation() {
        let text = currentText
        cancelAllTimers()

        guard let panel else { return }
        // Immediately hide the icon
        panel.contentView = nil
        panel.close()
        cleanup()

        onTranslateRequested?(text)
    }
}
