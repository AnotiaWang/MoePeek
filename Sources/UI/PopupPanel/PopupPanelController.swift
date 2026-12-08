import AppKit
import Defaults
import SwiftUI

/// Manages the lifecycle and positioning of the popup translation panel.
@MainActor
final class PopupPanelController: NSObject, NSWindowDelegate {
    var onDismiss: (() -> Void)?

    private var panel: PopupPanel?
    private var closingPanelCleanups: [ObjectIdentifier: ClosingPanelCleanup] = [:]
    private var dismissMonitor: PopupDismissMonitor?
    private var copyShortcutDismissTask: Task<Void, Never>?
    nonisolated(unsafe) private var panelMoveObserver: NSObjectProtocol?
    private var resultLayout = PopupResultLayout()
    private var resizeTask: Task<Void, Never>?
    private var resizeRetryTask: Task<Void, Never>?
    private var resizeStability = PopupResizeStability()
    private var liveResizeStartHeight: CGFloat?

    private let coordinator: TranslationCoordinator
    private let ttsCoordinator: TTSCoordinator?
    private let settingsController: SettingsWindowController?

    /// The app that was frontmost before we activated ourselves for input mode.
    private var previouslyActiveApp: NSRunningApplication?

    private let fadeInDuration: TimeInterval = 0.10
    private let fadeOutDuration: TimeInterval = 0.10

    init(
        coordinator: TranslationCoordinator,
        ttsCoordinator: TTSCoordinator? = nil,
        settingsController: SettingsWindowController? = nil
    ) {
        self.coordinator = coordinator
        self.ttsCoordinator = ttsCoordinator
        self.settingsController = settingsController
        super.init()
    }

    deinit {
        resizeTask?.cancel()
        resizeRetryTask?.cancel()
        if let observer = panelMoveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func showAtCursor() {
        let initialSize = setupPanel()
        guard let panel else { return }

        // Coordinator auto-unpins on non-nil globalError via didSet, so checking isPinned alone is safe.
        if coordinator.isPinned, panel.isVisible {
            panel.orderFront(nil)
            startDismissMonitor()
            return
        }

        let frame: NSRect
        if let origin = restoredOrigin(for: initialSize) {
            frame = NSRect(origin: origin, size: initialSize)
        } else {
            let cursorPos = NSEvent.mouseLocation
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(cursorPos) })
                ?? NSScreen.main
                ?? NSScreen.screens.first
            else { return }
            frame = PopupPositioning.panelFrame(
                contentSize: initialSize,
                cursor: cursorPos,
                screen: screen
            )
        }
        panel.suppressNextMoveSave += 1
        panel.setFrame(frame, display: true)
        // Non-activating: don't steal focus from the user's active app.
        // The panel will accept key events (and ⌘1...⌘9 copy shortcuts) once the user clicks
        // into it, since PopupPanel.canBecomeKey is true.
        presentPanel(panel, makeKey: false)
        scheduleResultResize()

        startDismissMonitor()
    }

    func showAtScreenCenter() {
        let initialSize = setupPanel()
        guard let panel else { return }

        let origin: NSPoint
        if let saved = restoredOrigin(for: initialSize) {
            origin = saved
        } else {
            let cursorPos = NSEvent.mouseLocation
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(cursorPos) })
                ?? NSScreen.main
                ?? NSScreen.screens.first
            else { return }
            let visibleFrame = screen.visibleFrame
            origin = NSPoint(
                x: visibleFrame.midX - initialSize.width / 2,
                y: visibleFrame.midY - initialSize.height / 2
            )
        }
        panel.suppressNextMoveSave += 1
        panel.setFrame(NSRect(origin: origin, size: initialSize), display: true)
        // Input mode needs the app activated so the panel can receive keyboard events.
        // Without this, makeKeyAndOrderFront alone won't route keystrokes to our panel
        // because macOS keeps delivering them to the previously active app.
        // Remember the previously active app so we can restore focus after dismissal.
        previouslyActiveApp = NSWorkspace.shared.frontmostApplication
        NSApp.activate(ignoringOtherApps: true)
        presentPanel(panel, makeKey: true)
        scheduleResultResize()
        panel.focusSourceInput()

        startDismissMonitor()
    }

    func dismiss(restoreFocus: Bool = true, animated: Bool = true) {
        resizeTask?.cancel()
        resizeTask = nil
        resizeRetryTask?.cancel()
        resizeRetryTask = nil
        copyShortcutDismissTask?.cancel()
        copyShortcutDismissTask = nil
        dismissMonitor?.stop()
        dismissMonitor = nil
        if let observer = panelMoveObserver {
            NotificationCenter.default.removeObserver(observer)
            panelMoveObserver = nil
        }
        liveResizeStartHeight = nil
        ttsCoordinator?.stop()

        let closingPanel = panel
        // Recreate panel on next show to ensure a fresh SwiftUI view tree,
        // avoiding stale @Observable state from previous translation sessions.
        // Detaching `panel` immediately also prevents races if `show*` runs right away.
        panel = nil

        if let closingPanel {
            closingPanel.delegate = nil
            closingPanel.onCopyResultShortcut = nil
            closingPanel.onSwapLanguagesShortcut = nil
            closingPanel.onOpenSettingsShortcut = nil
            closingPanel.onCloseShortcut = nil
            closingPanel.ignoresMouseEvents = true

            let shouldFade = animated
                && closingPanel.isVisible
                && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            if shouldFade {
                let panelID = ObjectIdentifier(closingPanel)
                let fallbackDelayMs = Int(fadeOutDuration * 1000) + 60
                let cleanup = ClosingPanelCleanup(
                    panel: closingPanel,
                    fallbackDelayMs: fallbackDelayMs
                ) { [weak self] in
                    self?.closingPanelCleanups.removeValue(forKey: panelID)
                }
                closingPanelCleanups[panelID] = cleanup
                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = fadeOutDuration
                    context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                    closingPanel.animator().alphaValue = 0
                }, completionHandler: {
                    MainActor.assumeIsolated {
                        cleanup.finish()
                    }
                })
            } else {
                closingPanel.contentView = nil
                closingPanel.orderOut(nil)
                closingPanel.close()
            }
        }

        resultLayout = PopupResultLayout()
        resizeStability = PopupResizeStability()
        coordinator.dismiss()
        onDismiss?()

        // Restore focus only when requested and MoePeek is still frontmost.
        if restoreFocus, let previousApp = previouslyActiveApp, NSRunningApplication.current.isActive {
            previousApp.activate()
        }
        previouslyActiveApp = nil
    }

    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    // MARK: - NSWindowDelegate

    nonisolated func windowWillStartLiveResize(_: Notification) {
        MainActor.assumeIsolated {
            guard let panel = self.panel else { return }
            liveResizeStartHeight = panel.frame.height
            panel.isUserResizing = true
        }
    }

    nonisolated func windowDidEndLiveResize(_: Notification) {
        MainActor.assumeIsolated {
            guard let panel = self.panel else { return }
            Defaults[.popupDefaultWidth] = Int(panel.frame.width)
            if let startHeight = liveResizeStartHeight,
               abs(panel.frame.height - startHeight) > 8 {
                Defaults[.popupDefaultHeight] = Int(panel.frame.height)
                panel.manualResizeGeneration = coordinator.translationGeneration
            }
            liveResizeStartHeight = nil
            panel.isUserResizing = false
            scheduleResultResize()
        }
    }

    // MARK: - Private

    private func openSettings() {
        let targetScreen = panel?.screen
        previouslyActiveApp = nil
        panel?.orderOut(nil)
        settingsController?.showWindow(on: targetScreen)
        dismiss(restoreFocus: false, animated: false)
    }

    private func presentPanel(_ panel: PopupPanel, makeKey: Bool) {
        let shouldFade = !panel.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if shouldFade {
            panel.alphaValue = 0
        } else {
            panel.alphaValue = 1
        }

        if makeKey {
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFront(nil)
        }

        if shouldFade {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = fadeInDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        }
    }

    private func makeRootBackdropView(wrapping hostingView: NSView, size: CGSize) -> NSView {
        let bounds = NSRect(origin: .zero, size: size)
        hostingView.frame = bounds
        hostingView.autoresizingMask = [.width, .height]

        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            let glassView = NSGlassEffectView(frame: bounds)
            glassView.style = .regular
            glassView.cornerRadius = PopupMetrics.panelCornerRadius
            // AppKit requires embedding solely via `contentView`, never `addSubview`.
            glassView.contentView = hostingView
            return glassView
        }
        #endif

        let effectView = NSVisualEffectView(frame: bounds)
        effectView.material = .popover
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = PopupMetrics.panelCornerRadius
        effectView.layer?.cornerCurve = .continuous
        effectView.layer?.masksToBounds = true
        effectView.addSubview(hostingView)
        return effectView
    }

    @discardableResult
    private func setupPanel() -> CGSize {
        if !closingPanelCleanups.isEmpty {
            let pending = Array(closingPanelCleanups.values)
            closingPanelCleanups.removeAll()
            for cleanup in pending {
                cleanup.finish()
            }
        }

        let initialSize = CGSize(
            width: CGFloat(Defaults[.popupDefaultWidth]),
            height: CGFloat(Defaults[.popupDefaultHeight])
        )

        if panel == nil {
            let newPanel = PopupPanel(contentRect: NSRect(origin: .zero, size: initialSize))
            newPanel.delegate = self
            newPanel.onCopyResultShortcut = { [weak self] index in
                self?.copyResultFromShortcut(atDisplayIndex: index) ?? false
            }
            newPanel.onOpenSettingsShortcut = { [weak self] in
                guard let self else { return false }
                self.openSettings()
                return true
            }
            newPanel.onCloseShortcut = { [weak self] in
                guard let self else { return false }
                self.dismiss()
                return true
            }
            let contentView = PopupView(
                coordinator: coordinator,
                onDismiss: { [weak self] in
                    self?.dismiss()
                },
                onOpenSettings: { [weak self] in
                    self?.openSettings()
                },
                onResultLayoutChange: { [weak self] layout in
                    self?.resultLayout = layout
                    self?.scheduleResultResize()
                }
            )
            .environment(\.popupPanel, newPanel)
            .environment(\.ttsCoordinator, ttsCoordinator)
            let hostingView = NSHostingView(rootView: contentView)
            // Prevent NSHostingView from auto-resizing the window on content changes,
            // which causes an infinite constraint update loop during streaming.
            hostingView.sizingOptions = []
            newPanel.contentView = makeRootBackdropView(wrapping: hostingView, size: initialSize)
            panel = newPanel
            panelMoveObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didMoveNotification,
                object: newPanel,
                queue: .main
            ) { [weak self, weak newPanel] _ in
                guard let panel = newPanel else { return }
                MainActor.assumeIsolated {
                    self?.handlePanelMove(panel)
                }
            }
        }

        return initialSize
    }

    private func handlePanelMove(_ panel: PopupPanel) {
        if panel.suppressNextMoveSave > 0 {
            panel.suppressNextMoveSave -= 1
            return
        }
        guard Defaults[.popupRememberPosition] else { return }
        let f = panel.frame
        Defaults[.popupLastTopLeftX] = Double(f.origin.x)
        Defaults[.popupLastTopLeftY] = Double(f.origin.y + f.height)
        Defaults[.popupHasSavedPosition] = true
    }

    private func scheduleResultResize() {
        guard resizeTask == nil else { return }
        // Leave SwiftUI's update transaction before setFrame can trigger another layout.
        // Coalesce pending measurements and read the latest snapshot when the task runs.
        resizeTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let self else { return }
            self.resizeTask = nil
            self.resizeForResultContent()
        }
    }

    private func resizeForResultContent() {
        resizeRetryTask?.cancel()
        resizeRetryTask = nil
        let generation = coordinator.translationGeneration
        guard let panel, panel.isVisible, !panel.isUserResizing,
              panel.manualResizeGeneration != generation,
              let resultContentHeight = resultLayout.contentHeight,
              let resultViewportHeight = resultLayout.viewportHeight,
              let measuredContainerHeight = resultLayout.containerHeight,
              resultViewportHeight > 0,
              let screen = panel.screen ?? NSScreen.screens.first(where: { $0.frame.intersects(panel.frame) })
        else { return }

        let frame = PopupPanelSizing.frameToFit(
            currentFrame: panel.frame,
            contentHeight: resultContentHeight,
            viewportHeight: resultViewportHeight,
            measuredContainerHeight: measuredContainerHeight,
            baselineHeight: CGFloat(Defaults[.popupDefaultHeight]),
            maximumHeight: panel.maxSize.height,
            visibleFrame: screen.visibleFrame
        )
        guard abs(frame.height - panel.frame.height) > 0.5
            || abs(frame.origin.y - panel.frame.origin.y) > 0.5
        else { return }
        switch resizeStability.decision(from: panel.frame, to: frame, generation: generation, now: .now) {
        case .keep:
            return
        case let .retry(deadline):
            resizeRetryTask = Task { @MainActor [weak self] in
                do {
                    try await ContinuousClock().sleep(until: deadline)
                } catch { return }
                guard !Task.isCancelled, let self else { return }
                self.resizeRetryTask = nil
                guard self.coordinator.translationGeneration == generation else { return }
                self.resizeForResultContent()
            }
            return
        case .resize:
            break
        }
        if abs(frame.origin.y - panel.frame.origin.y) > 0.5 {
            panel.suppressNextMoveSave += 1
        }
        panel.setFrame(frame, display: true)
    }

    private func copyResultFromShortcut(atDisplayIndex index: Int) -> Bool {
        guard coordinator.copyResult(atDisplayIndex: index) else { return false }

        copyShortcutDismissTask?.cancel()
        copyShortcutDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
        return true
    }

    /// Returns the persisted last-dragged origin if the feature is enabled and a position has been
    /// saved. The persisted point is the top-left corner, so we derive the NSWindow origin
    /// (bottom-left) by subtracting the current panel height — this keeps the visual position
    /// anchored even when the panel's width or height differs from the previously saved session.
    /// The result is clamped to the visible frame of the screen containing the saved top-left so a
    /// resized-larger panel doesn't spill off the edge.
    private func restoredOrigin(for size: CGSize) -> NSPoint? {
        guard Defaults[.popupRememberPosition], Defaults[.popupHasSavedPosition] else { return nil }
        let topLeft = NSPoint(
            x: Defaults[.popupLastTopLeftX],
            y: Defaults[.popupLastTopLeftY]
        )
        let origin = NSPoint(x: topLeft.x, y: topLeft.y - size.height)
        let candidate = NSRect(origin: origin, size: size)

        // Prefer the screen that contained the saved top-left point; otherwise any screen the
        // candidate rect still overlaps. If neither holds (e.g. external display disconnected),
        // fall back to cursor/center logic.
        guard let screen = NSScreen.screens.first(where: { $0.visibleFrame.contains(topLeft) })
            ?? NSScreen.screens.first(where: { $0.visibleFrame.intersects(candidate) })
        else { return nil }

        return clampOrigin(origin, size: size, into: screen.visibleFrame)
    }

    private func clampOrigin(_ origin: NSPoint, size: CGSize, into bounds: NSRect) -> NSPoint {
        let padding: CGFloat = 8
        let minX = bounds.minX + padding
        let maxX = bounds.maxX - size.width - padding
        let minY = bounds.minY + padding
        let maxY = bounds.maxY - size.height - padding
        // If the screen is smaller than the panel along an axis, fall back to the min edge.
        let clampedX = maxX >= minX ? min(max(origin.x, minX), maxX) : minX
        let clampedY = maxY >= minY ? min(max(origin.y, minY), maxY) : minY
        return NSPoint(x: clampedX, y: clampedY)
    }

    private func startDismissMonitor() {
        guard let panel else { return }
        dismissMonitor?.stop()
        dismissMonitor = PopupDismissMonitor(
            panel: panel,
            isPinned: { [weak self] in self?.coordinator.isPinned ?? false }
        ) { [weak self] in
            self?.dismiss()
        }
        dismissMonitor?.start()
    }
}

/// Ensures a fading-out panel is always ordered out and closed even if Core Animation
/// completion callbacks are throttled or suppressed (e.g. headless test hosts or locked screens).
@MainActor
private final class ClosingPanelCleanup {
    private var panel: PopupPanel?
    private var fallbackTask: Task<Void, Never>?
    private var onComplete: (() -> Void)?

    init(panel: PopupPanel, fallbackDelayMs: Int, onComplete: @escaping () -> Void) {
        self.panel = panel
        self.onComplete = onComplete
        self.fallbackTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(fallbackDelayMs))
            self.finish()
        }
    }

    func finish() {
        guard let panel else { return }
        self.panel = nil
        fallbackTask?.cancel()
        fallbackTask = nil
        let complete = onComplete
        onComplete = nil
        panel.contentView = nil
        panel.orderOut(nil)
        panel.close()
        complete?()
    }
}
