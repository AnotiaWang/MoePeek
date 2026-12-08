import AppKit
import Testing
@testable import MoePeek

@Suite struct PopupPanelSizingTests {
    private let visibleFrame = NSRect(x: 0, y: 0, width: 1_440, height: 900)

    @Test func ignoresImmediateHeightReversalButAllowsLaterOrNewGenerationShrink() {
        let small = NSRect(x: 120, y: 300, width: 450, height: 350)
        let tall = NSRect(x: 120, y: 280, width: 450, height: 370)
        let now = ContinuousClock.now
        var stability = PopupResizeStability()

        let firstGrowth = stability.decision(from: small, to: tall, generation: 1, now: now)
        #expect(firstGrowth == .resize)
        let deadline = now + .milliseconds(300)
        let immediateShrink = stability.decision(from: tall, to: small, generation: 1, now: now + .milliseconds(16))
        #expect(immediateShrink == .retry(at: deadline))
        let shrinkAtDeadline = stability.decision(from: tall, to: small, generation: 1, now: deadline)
        #expect(shrinkAtDeadline == .resize)

        let repeatedGrowth = stability.decision(from: small, to: tall, generation: 1, now: deadline)
        #expect(repeatedGrowth == .resize)
        let repeatedShrink = stability.decision(from: tall, to: small, generation: 1, now: deadline + .milliseconds(16))
        #expect(repeatedShrink == .keep)
        let newGenerationShrink = stability.decision(from: tall, to: small, generation: 2, now: deadline + .milliseconds(32))
        #expect(newGenerationShrink == .resize)
    }

    @Test func allowsShrinkToADifferentHeight() {
        let small = NSRect(x: 120, y: 300, width: 450, height: 350)
        let tall = NSRect(x: 120, y: 250, width: 450, height: 400)
        let medium = NSRect(x: 120, y: 275, width: 450, height: 375)
        let now = ContinuousClock.now
        var stability = PopupResizeStability()

        let growth = stability.decision(from: small, to: tall, generation: 1, now: now)
        #expect(growth == .resize)
        let shrink = stability.decision(from: tall, to: medium, generation: 1, now: now + .milliseconds(16))
        #expect(shrink == .resize)
    }

    @Test func bottomEdgeClampDoesNotRestartTheSameHeightCycle() {
        let initial = NSRect(x: 120, y: 20, width: 450, height: 350)
        func fitting(_ frame: NSRect, contentHeight: CGFloat) -> NSRect {
            PopupPanelSizing.frameToFit(
                currentFrame: frame,
                contentHeight: contentHeight,
                viewportHeight: frame.height - 100,
                measuredContainerHeight: frame.height,
                baselineHeight: 350,
                maximumHeight: 800,
                visibleFrame: visibleFrame
            )
        }
        let tall = fitting(initial, contentHeight: 300)
        let short = fitting(tall, contentHeight: 250)
        #expect(tall.minY == visibleFrame.minY + 8)
        #expect(short.height == initial.height)
        #expect(short.minY > initial.minY)

        var stability = PopupResizeStability()
        let now = ContinuousClock.now
        let deadline = now + .milliseconds(300)
        let growth = stability.decision(from: initial, to: tall, generation: 1, now: now)
        #expect(growth == .resize)
        let shrink = stability.decision(from: tall, to: short, generation: 1, now: now + .milliseconds(16))
        #expect(shrink == .retry(at: deadline))
        let retriedShrink = stability.decision(from: tall, to: short, generation: 1, now: deadline)
        #expect(retriedShrink == .resize)

        let repeatedTall = fitting(short, contentHeight: 300)
        let repeatedGrowth = stability.decision(from: short, to: repeatedTall, generation: 1, now: deadline)
        #expect(repeatedGrowth == .resize)
        let repeatedShrink = stability.decision(from: repeatedTall, to: short, generation: 1, now: deadline + .milliseconds(16))
        #expect(repeatedShrink == .keep)
    }

    @Test func roundsUpFractionalFitAndSettlesAtTheSameHeight() {
        let current = NSRect(x: 120, y: 300, width: 450, height: 350)
        let fitted = PopupPanelSizing.frameToFit(
            currentFrame: current,
            contentHeight: 250.25,
            viewportHeight: 250,
            measuredContainerHeight: 350,
            baselineHeight: 350,
            maximumHeight: 800,
            visibleFrame: visibleFrame
        )
        #expect(fitted.height == 351)
        let measuredAgain = PopupPanelSizing.frameToFit(
            currentFrame: fitted,
            contentHeight: 250.25,
            viewportHeight: 251,
            measuredContainerHeight: 351,
            baselineHeight: 350,
            maximumHeight: 800,
            visibleFrame: visibleFrame
        )
        #expect(measuredAgain == fitted)
    }

    @Test func shortResultStaysAtBaselineAndKeepsTopEdge() {
        let current = NSRect(x: 120, y: 300, width: 450, height: 350)

        let result = PopupPanelSizing.frameToFit(
            currentFrame: current,
            contentHeight: 100,
            viewportHeight: 250,
            measuredContainerHeight: 350,
            baselineHeight: 350,
            maximumHeight: 800,
            visibleFrame: visibleFrame
        )

        #expect(result.height == 350)
        #expect(result.maxY == current.maxY)
        #expect(result.origin.x == current.origin.x)
    }

    @Test func longResultGrowsToFitContentAndKeepsTopEdge() {
        let current = NSRect(x: 120, y: 300, width: 450, height: 350)

        let result = PopupPanelSizing.frameToFit(
            currentFrame: current,
            contentHeight: 500,
            viewportHeight: 250,
            measuredContainerHeight: 350,
            baselineHeight: 350,
            maximumHeight: 800,
            visibleFrame: visibleFrame
        )

        #expect(result.height == 600) // 100pt chrome + 500pt result content
        #expect(result.maxY == current.maxY)
        #expect(result.origin.x == current.origin.x)
    }

    @Test func growthIsCappedByMaximumAndViewportAndClampedOnScreen() {
        let current = NSRect(x: 120, y: 100, width: 450, height: 350)
        let smallVisibleFrame = NSRect(x: 0, y: 0, width: 800, height: 500)

        let screenCapped = PopupPanelSizing.frameToFit(
            currentFrame: current,
            contentHeight: 2_000,
            viewportHeight: 250,
            measuredContainerHeight: 350,
            baselineHeight: 350,
            maximumHeight: 800,
            visibleFrame: smallVisibleFrame
        )
        #expect(screenCapped.height == 484) // 500pt viewport minus 8pt top/bottom padding
        #expect(screenCapped.minY == 8)
        #expect(screenCapped.maxY <= smallVisibleFrame.maxY - 8)

        let maximumCapped = PopupPanelSizing.frameToFit(
            currentFrame: current,
            contentHeight: 2_000,
            viewportHeight: 250,
            measuredContainerHeight: 350,
            baselineHeight: 350,
            maximumHeight: 420,
            visibleFrame: visibleFrame
        )
        #expect(maximumCapped.height == 420)
        #expect(maximumCapped.maxY == current.maxY)
    }

    @Test func laterShortResultShrinksBackToBaseline() {
        let tallCurrent = NSRect(x: 120, y: 50, width: 450, height: 600)

        let result = PopupPanelSizing.frameToFit(
            currentFrame: tallCurrent,
            contentHeight: 100,
            viewportHeight: 500,
            measuredContainerHeight: 600,
            baselineHeight: 350,
            maximumHeight: 800,
            visibleFrame: visibleFrame
        )

        #expect(result.height == 350)
        #expect(result.maxY == tallCurrent.maxY)
        #expect(result.origin.x == tallCurrent.origin.x)
    }

    @Test func usesMeasuredLayoutWhenPanelFrameHasAlreadyGrown() {
        let current = NSRect(x: 120, y: 50, width: 450, height: 600)

        let result = PopupPanelSizing.frameToFit(
            currentFrame: current,
            contentHeight: 550,
            viewportHeight: 250,
            measuredContainerHeight: 350,
            baselineHeight: 350,
            maximumHeight: 800,
            visibleFrame: visibleFrame
        )

        #expect(result.height == 650)
    }
}
