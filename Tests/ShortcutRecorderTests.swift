import AppKit
import Defaults
import KeyboardShortcuts
import Testing
@testable import MoePeek

@MainActor
struct ShortcutRecorderTests {
    @Test func globalShortcutConflictExcludesOnlyTheActionBeingRecorded() {
        let shortcut = KeyboardShortcuts.Shortcut(.d, modifiers: .option)
        let assignments: [KeyboardShortcuts.Name: KeyboardShortcuts.Shortcut] = [.translateSelection: shortcut]
        let lookup = { (name: KeyboardShortcuts.Name) in assignments[name] }

        #expect(KeyboardShortcuts.Name.isGlobalTranslationShortcutInUse(shortcut, excluding: .inputTranslation, shortcutForName: lookup))
        #expect(!KeyboardShortcuts.Name.isGlobalTranslationShortcutInUse(shortcut, excluding: .translateSelection, shortcutForName: lookup))
        #expect(KeyboardShortcuts.Name.isGlobalTranslationShortcutInUse(shortcut, shortcutForName: lookup))
    }

    @Test func transientEndEditingKeepsRecordingWhileFieldEditorStillHasFocus() async throws {
        let recorder = KeyboardShortcuts.RecorderCocoa(for: .init(UUID().uuidString))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 80),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer {
            window.makeFirstResponder(nil)
            window.contentView = nil
            window.close()
        }

        recorder.frame = NSRect(x: 20, y: 20, width: 150, height: 24)
        window.contentView?.addSubview(recorder)
        let idlePrompt = recorder.placeholderString
        try #require(window.makeFirstResponder(recorder))
        let editor = try #require(recorder.currentEditor())
        try #require(window.firstResponder === editor)
        let recordingPrompt = recorder.placeholderString
        try #require(recordingPrompt != idlePrompt)

        recorder.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: recorder))
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }

        #expect(recorder.placeholderString == recordingPrompt)
    }

    @Test func swapShortcutReservesStandardSettingsShortcut() {
        #expect(SwapLanguagesShortcut.isReserved(.init(.comma, modifiers: .command)))
        #expect(!SwapLanguagesShortcut.isReserved(.init(.y, modifiers: [.option, .shift])))
    }

    @Test func updatedDefaultPreferencesMatchExpectations() {
        #expect(Defaults.Keys.popupFontSize.defaultValue == 13)
        #expect(Defaults.Keys.smartTranslationRestoresLastResult.defaultValue == true)
    }
}
