import Foundation
import Testing
@testable import MoePeek

@MainActor
@Suite struct SmartTranslationResolverTests {
    @Test func waitsForBackgroundCopyRestorationBeforeSnapshot() async {
        let gate = ClipboardAccessGate()
        #expect(await gate.acquire())
        var clipboard = "temporary simulated copy"
        var started = false
        let task = Task {
            await SmartTranslationResolver.resolve(
                captureClipboardSnapshot: {
                    started = true
                    guard await gate.acquire() else { return nil }
                    defer { gate.release() }
                    return .init(rtfd: nil, rtf: nil, html: nil, plain: clipboard)
                },
                grabSelection: { nil }
            )
        }
        while !started { await Task.yield() }
        clipboard = "restored original"
        gate.release()
        #expect(await task.value == .clipboard(.plain("restored original")))
    }

    @Test func snapshotsClipboardBeforeGrabbingSelection() async {
        var events: [String] = []
        let selection = RichSourceDocument.plain("selected")

        let result = await SmartTranslationResolver.resolve(
            captureClipboardSnapshot: {
                events.append("snapshot")
                return .init(rtfd: nil, rtf: nil, html: nil, plain: "clipboard")
            },
            grabSelection: {
                events.append("selection")
                return selection
            }
        )

        #expect(events == ["snapshot", "selection"])
        #expect(result == .selection(selection))
    }

    @Test func fallsBackToInvocationTimeClipboardSnapshot() async {
        var clipboard = "before shortcut"

        let result = await SmartTranslationResolver.resolve(
            captureClipboardSnapshot: {
                .init(rtfd: nil, rtf: nil, html: nil, plain: clipboard)
            },
            grabSelection: {
                clipboard = "written by simulated copy"
                return nil
            }
        )

        #expect(result == .clipboard(.plain("before shortcut")))
    }

    @Test func ignoresWhitespaceOnlySelectionAndFallsBackToClipboard() async {
        let result = await SmartTranslationResolver.resolve(
            captureClipboardSnapshot: {
                .init(rtfd: nil, rtf: nil, html: nil, plain: "clipboard")
            },
            grabSelection: { .plain(" \n\t") }
        )

        #expect(result == .clipboard(.plain("clipboard")))
    }

    @Test func entersManualInputWhenSelectionAndClipboardAreEmpty() async {
        let result = await SmartTranslationResolver.resolve(
            captureClipboardSnapshot: { nil },
            grabSelection: { nil }
        )

        #expect(result == .manualInput)
    }

    @Test(arguments: [nil, "", " \n\t", "selected"] as [String?])
    func skipsClipboardSnapshotWhenFallbackIsDisabled(selection: String?) async {
        let result = await SmartTranslationResolver.resolve(
            usesClipboardFallback: false,
            captureClipboardSnapshot: {
                Issue.record("A disabled clipboard fallback must not capture a snapshot")
                return .init(rtfd: nil, rtf: nil, html: nil, plain: "clipboard")
            },
            grabSelection: { selection.map(RichSourceDocument.plain) }
        )

        #expect(result == (selection == "selected" ? .selection(.plain("selected")) : .manualInput))
    }

    @Test func preservesRichSelectionAttachments() async {
        let attachment = SourceImageAttachment(id: "img-1", data: Data([1, 2, 3]))
        let selection = RichSourceDocument(
            markdown: "![img-1](moepeek-attachment:img-1)",
            attachments: ["img-1": attachment]
        )

        let result = await SmartTranslationResolver.resolve(
            captureClipboardSnapshot: {
                .init(rtfd: nil, rtf: nil, html: nil, plain: "clipboard")
            },
            grabSelection: { selection }
        )

        #expect(result == .selection(selection))
    }

    @Test func preservesRichClipboardSnapshotWhenSelectionIsEmpty() async {
        let html = Data("<p><b>Bold</b> clipboard</p>".utf8)

        let result = await SmartTranslationResolver.resolve(
            captureClipboardSnapshot: {
                .init(rtfd: nil, rtf: nil, html: html, plain: "Bold clipboard")
            },
            grabSelection: { nil }
        )

        #expect(result == .clipboard(.init(markdown: "**Bold** clipboard", attachments: [:])))
    }

    @Test func cancelledResolutionDoesNotApplyCapturedContent() async {
        let task = Task { @MainActor in
            await SmartTranslationResolver.resolve(
                captureClipboardSnapshot: {
                    .init(rtfd: nil, rtf: nil, html: nil, plain: "clipboard")
                },
                grabSelection: { .plain("selected") }
            )
        }
        task.cancel()

        #expect(await task.value == .cancelled)
    }
}
