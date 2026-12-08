import AppKit
import KeyboardShortcuts
import SwiftUI

/// Prevents collisions with other MoePeek actions, including the popup-local swap binding.
struct GlobalShortcutRecorder: View {
    private let title: LocalizedStringKey
    private let name: KeyboardShortcuts.Name

    init(_ title: LocalizedStringKey, name: KeyboardShortcuts.Name) {
        self.title = title
        self.name = name
    }

    var body: some View {
        KeyboardShortcuts.Recorder(title, name: name)
            .shortcutValidation { shortcut in
                if shortcut == SwapLanguagesShortcut.current ||
                    KeyboardShortcuts.Name.isGlobalTranslationShortcutInUse(shortcut, excluding: name) {
                    return .disallow(reason: String(localized: "This shortcut is already assigned to another MoePeek action. Clear that binding first."))
                }
                return .allow
            }
    }
}

/// Reuses the package recorder while keeping this shortcut local to the popup.
struct LocalShortcutRecorder: View {
    @State private var lastAcceptedShortcut = SwapLanguagesShortcut.current

    var body: some View {
        KeyboardShortcuts.Recorder("Swap Languages", name: .swapLanguages) { shortcut in
            if let shortcut, SwapLanguagesShortcut.isReserved(shortcut) {
                NSSound.beep()
                KeyboardShortcuts.setShortcut(lastAcceptedShortcut, for: .swapLanguages)
            } else {
                lastAcceptedShortcut = shortcut
            }

            SwapLanguagesShortcut.recorderDidChange()
        }
        .shortcutValidation { shortcut in
            if KeyboardShortcuts.Name.isGlobalTranslationShortcutInUse(shortcut) {
                return .disallow(reason: String(localized: "This shortcut is already assigned to another MoePeek action. Clear that binding first."))
            }
            if SwapLanguagesShortcut.isReserved(shortcut) {
                return .disallow(reason: String(localized: "This shortcut is reserved for system or text editing actions in the popup."))
            }
            return .allow
        }
    }
}
