import AppKit
import Defaults
import Observation
import SwiftUI

/// Top-level preference panes displayed in the native macOS `NSToolbar`.
enum SettingsPane: String, CaseIterable, Sendable {
    case general
    case services
    case audio
    case excludedApps
    case about

    init(tab: SettingsTab) {
        switch tab {
        case .general: self = .general
        case .services, .providerOrder: self = .services
        case .audio: self = .audio
        case .excludedApps: self = .excludedApps
        case .about: self = .about
        }
    }

    var persistedTab: SettingsTab {
        switch self {
        case .general: .general
        case .services: .services
        case .audio: .audio
        case .excludedApps: .excludedApps
        case .about: .about
        }
    }

    var title: String {
        switch self {
        case .general: String(localized: "General")
        case .services: String(localized: "Services")
        case .audio: String(localized: "Audio")
        case .excludedApps: String(localized: "Excluded Apps")
        case .about: String(localized: "About")
        }
    }

    var symbolName: String {
        switch self {
        case .general: "gearshape"
        case .services: "globe"
        case .audio: "speaker.wave.2"
        case .excludedApps: "xmark.app"
        case .about: "info.circle"
        }
    }

    var toolbarIdentifier: NSToolbarItem.Identifier {
        NSToolbarItem.Identifier(rawValue)
    }
}

/// Shared observable navigation state bridging AppKit `NSToolbar` and SwiftUI `SettingsView`.
@MainActor @Observable
final class SettingsSelectionModel {
    var selectedPane: SettingsPane
    var openProviderOrderOnAppear: Bool

    init(initialTab: SettingsTab = Defaults[.selectedSettingsTab]) {
        self.selectedPane = SettingsPane(tab: initialTab)
        self.openProviderOrderOnAppear = (initialTab == .providerOrder)
    }
}

/// Manages the Settings window lifecycle using AppKit NSWindow + NSToolbar (.preference) + NSHostingView,
/// avoiding SwiftUI's Settings scene which resets activation policy to .regular on launch and causes
/// the Dock icon to appear despite LSUIElement=YES.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate, NSToolbarDelegate {
    private static let frameAutosaveName = NSWindow.FrameAutosaveName("MoePeekSettingsWindow")
    private static let toolbarIdentifier = NSToolbar.Identifier("MoePeekSettingsToolbar")
    private static let defaultSize = NSSize(width: 740, height: 580)
    private static let minSize = NSSize(width: 700, height: 480)

    private var window: NSWindow?
    private var selectionModel = SettingsSelectionModel()
    private var needsRestorePolicy = false

    private let registry: TranslationProviderRegistry
    private let ttsRegistry: TTSProviderRegistry
    private let ttsCoordinator: TTSCoordinator
    private let updaterController: UpdaterController?

    init(
        registry: TranslationProviderRegistry,
        ttsRegistry: TTSProviderRegistry,
        ttsCoordinator: TTSCoordinator,
        updaterController: UpdaterController?
    ) {
        self.registry = registry
        self.ttsRegistry = ttsRegistry
        self.ttsCoordinator = ttsCoordinator
        self.updaterController = updaterController
    }

    func showWindow(on preferredScreen: NSScreen? = nil) {
        // Temporarily switch to .regular so the Settings window reliably activates in front of
        // other apps when opened from a non-activating LSUIElement panel or full-screen Space.
        if NSApp.activationPolicy() == .accessory {
            NSApp.setActivationPolicy(.regular)
            needsRestorePolicy = true
        }

        if let window {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.collectionBehavior.insert(.moveToActiveSpace)
            if let preferredScreen, window.screen != preferredScreen {
                centerWindow(window, on: preferredScreen)
            }
            bringToFront(window)
            return
        }

        selectionModel = SettingsSelectionModel(initialTab: Defaults[.selectedSettingsTab])

        let settingsView = SettingsView(
            selectionModel: selectionModel,
            registry: registry,
            ttsRegistry: ttsRegistry,
            ttsCoordinator: ttsCoordinator,
            updaterController: updaterController
        )
        let hostingView = NSHostingView(rootView: settingsView)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        window.contentMinSize = Self.minSize
        window.collectionBehavior = [.moveToActiveSpace]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.delegate = self

        let toolbar = NSToolbar(identifier: Self.toolbarIdentifier)
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        toolbar.selectedItemIdentifier = selectionModel.selectedPane.toolbarIdentifier
        window.toolbar = toolbar
        window.title = selectionModel.selectedPane.title

        let restored = window.setFrameUsingName(Self.frameAutosaveName)
        if !restored {
            if let preferredScreen {
                centerWindow(window, on: preferredScreen)
            } else {
                window.center()
            }
        } else if let preferredScreen, !window.frame.intersects(preferredScreen.visibleFrame) {
            centerWindow(window, on: preferredScreen)
        }
        clampWindowToScreen(window, preferredScreen: preferredScreen)
        window.setFrameAutosaveName(Self.frameAutosaveName)

        self.window = window
        bringToFront(window)
    }

    // MARK: - Actions

    @objc private func selectToolbarItem(_ sender: NSToolbarItem) {
        guard let pane = SettingsPane(rawValue: sender.itemIdentifier.rawValue) else { return }
        selectionModel.selectedPane = pane
        if pane != .services {
            selectionModel.openProviderOrderOnAppear = false
        }
        Defaults[.selectedSettingsTab] = pane.persistedTab
        window?.toolbar?.selectedItemIdentifier = pane.toolbarIdentifier
        window?.title = pane.title
    }

    // MARK: - Window Positioning & Activation

    private func bringToFront(_ window: NSWindow) {
        window.orderFrontRegardless()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)

        // Fallback on the next run-loop turn in case .accessory -> .regular transition
        // finishes after the synchronous activation call.
        DispatchQueue.main.async { [weak window] in
            guard let window, window.isVisible else { return }
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
    }

    private func centerWindow(_ window: NSWindow, on screen: NSScreen) {
        let visible = screen.visibleFrame
        let width = min(max(window.frame.width, Self.minSize.width), visible.width - 40)
        let height = min(max(window.frame.height, Self.minSize.height), visible.height - 40)
        let origin = NSPoint(
            x: visible.midX - width / 2,
            y: visible.midY - height / 2
        )
        window.setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: false)
    }

    private func clampWindowToScreen(_ window: NSWindow, preferredScreen: NSScreen?) {
        guard let screen = preferredScreen ?? window.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        var frame = window.frame
        if frame.height > visible.height - 20 {
            frame.size.height = max(Self.minSize.height, visible.height - 20)
            frame.origin.y = visible.maxY - frame.size.height
        }
        if frame.width > visible.width - 20 {
            frame.size.width = max(Self.minSize.width, visible.width - 20)
            frame.origin.x = visible.midX - frame.size.width / 2
        }
        window.setFrame(frame, display: false)
    }

    private func restorePolicyIfNeeded(excluding closingWindow: NSWindow?) {
        guard needsRestorePolicy else { return }
        needsRestorePolicy = false
        guard !Defaults[.showInDock] else { return }
        let hasOtherVisibleTitledWindow = NSApp.windows.contains { other in
            other !== closingWindow && other.isVisible && other.styleMask.contains(.titled)
        }
        if !hasOtherVisibleTitledWindow {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    // MARK: - NSWindowDelegate

    nonisolated func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            let closingWindow = (notification.object as? NSWindow) ?? self.window
            self.window?.toolbar?.delegate = nil
            self.window?.toolbar = nil
            self.window?.contentView = nil
            self.window = nil
            self.restorePolicyIfNeeded(excluding: closingWindow)
        }
    }

    // MARK: - NSToolbarDelegate

    nonisolated func toolbarDefaultItemIdentifiers(_: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsPane.allCases.map(\.toolbarIdentifier)
    }

    nonisolated func toolbarAllowedItemIdentifiers(_: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsPane.allCases.map(\.toolbarIdentifier)
    }

    nonisolated func toolbarSelectableItemIdentifiers(_: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsPane.allCases.map(\.toolbarIdentifier)
    }

    nonisolated func toolbar(
        _: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar _: Bool
    ) -> NSToolbarItem? {
        MainActor.assumeIsolated {
            guard let pane = SettingsPane(rawValue: itemIdentifier.rawValue) else { return nil }
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = pane.title
            item.paletteLabel = pane.title
            item.toolTip = pane.title
            item.image = NSImage(systemSymbolName: pane.symbolName, accessibilityDescription: pane.title)
            item.target = self
            item.action = #selector(selectToolbarItem(_:))
            return item
        }
    }
}
