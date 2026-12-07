import AppKit
import KeyboardShortcuts
import Testing

@MainActor
struct ShortcutRecorderTests {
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
}
