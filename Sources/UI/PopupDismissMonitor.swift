import AppKit

/// Monitors for clicks outside the panel and Escape key to dismiss the popup.
@MainActor
final class PopupDismissMonitor {
    private let panel: NSPanel
    private let isPinned: @MainActor () -> Bool
    private let onDismiss: @MainActor () -> Void

    nonisolated(unsafe) private var globalClickMonitor: Any?
    nonisolated(unsafe) private var globalKeyMonitor: Any?
    nonisolated(unsafe) private var localClickMonitor: Any?
    nonisolated(unsafe) private var localKeyMonitor: Any?

    init(
        panel: NSPanel,
        isPinned: @escaping @MainActor () -> Bool = { false },
        onDismiss: @escaping @MainActor () -> Void
    ) {
        self.panel = panel
        self.isPinned = isPinned
        self.onDismiss = onDismiss
    }

    func start() {
        // Global monitors: clicks and keys in OTHER applications
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor in
                self?.dismissForOutsideClick()
            }
        }

        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Escape
                Task { @MainActor in
                    self?.dismissForGlobalEscape()
                }
            }
        }

        // Local monitors: clicks and keys in OUR app (global monitors don't capture these)
        localClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            guard let self else { return event }
            if self.isOutsideClick(in: event.window, at: event.locationInWindow) {
                Task { @MainActor [weak self] in
                    self?.dismissForOutsideClick()
                }
            }
            return event
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == 53 else { return event } // Escape
            guard self.shouldConsumeLocalEscape(for: event.window) else {
                return event
            }
            Task { @MainActor [weak self] in
                self?.onDismiss()
            }
            return nil // Consume the event
        }
    }

    func shouldConsumeLocalEscape(for eventWindow: NSWindow?) -> Bool {
        // Let popovers, menus, sheets, or other windows handle Escape first.
        if let eventWindow, eventWindow !== panel {
            return false
        }
        if panel.attachedSheet != nil {
            return false
        }
        if let popupPanel = panel as? PopupPanel,
           popupPanel.reasoningPopoverWindows.allObjects.contains(where: \.isVisible) {
            return false
        }
        if panel.childWindows?.contains(where: \.isVisible) == true {
            return false
        }
        // Let IME cancel marked text composition instead of closing the whole panel.
        if let textView = panel.firstResponder as? NSTextView, textView.hasMarkedText() {
            return false
        }
        return true
    }

    func isOutsideClick(in window: NSWindow?, at location: NSPoint) -> Bool {
        if window === panel {
            return panel.contentView.map { !$0.frame.contains(location) } ?? false
        }
        var candidate = window
        while let window = candidate {
            if window === panel || (panel as? PopupPanel)?.reasoningPopoverWindows.contains(window) == true {
                return false
            }
            candidate = window.parent
        }
        return true
    }

    private func dismissForOutsideClick() {
        guard !isPinned() else { return }
        onDismiss()
    }

    private func dismissForGlobalEscape() {
        guard !isPinned() else { return }
        onDismiss()
    }

    func stop() {
        if let monitor = globalClickMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = globalKeyMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = localClickMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = localKeyMonitor { NSEvent.removeMonitor(monitor) }

        globalClickMonitor = nil
        globalKeyMonitor = nil
        localClickMonitor = nil
        localKeyMonitor = nil
    }

    deinit {
        // Safety: remove monitors if stop() wasn't called
        if let monitor = globalClickMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = globalKeyMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = localClickMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = localKeyMonitor { NSEvent.removeMonitor(monitor) }
    }
}
