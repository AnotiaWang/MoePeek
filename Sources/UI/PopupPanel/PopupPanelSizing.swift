import AppKit

struct PopupResultLayout: Equatable {
    var contentHeight: CGFloat?
    var viewportHeight: CGFloat?
    var containerHeight: CGFloat?
}

enum PopupPanelSizing {
    static func frameToFit(
        currentFrame: NSRect,
        contentHeight: CGFloat,
        viewportHeight: CGFloat,
        measuredContainerHeight: CGFloat,
        baselineHeight: CGFloat,
        maximumHeight: CGFloat,
        visibleFrame: NSRect
    ) -> NSRect {
        let padding: CGFloat = 8
        let chromeHeight = max(measuredContainerHeight - viewportHeight, 0)
        let desiredHeight = max(baselineHeight, ceil(chromeHeight + contentHeight))
        let screenLimit = max(visibleFrame.height - 2 * padding, 0)
        let height = min(desiredHeight, maximumHeight, screenLimit)
        let top = currentFrame.maxY
        let minY = visibleFrame.minY + padding
        let maxY = visibleFrame.maxY - height - padding
        let y = maxY >= minY ? min(max(top - height, minY), maxY) : minY
        return NSRect(x: currentFrame.minX, y: y, width: currentFrame.width, height: height)
    }
}

struct PopupResizeStability {
    private struct Growth {
        let from: NSRect
        let to: NSRect
        let generation: Int
        let time: ContinuousClock.Instant
    }

    private var lastGrowth: Growth?

    mutating func allowsResize(from current: NSRect, to proposed: NSRect, generation: Int, now: ContinuousClock.Instant) -> Bool {
        if proposed.height > current.height + 0.5 {
            lastGrowth = Growth(from: current, to: proposed, generation: generation, time: now)
        } else if proposed.height < current.height - 0.5,
                  let growth = lastGrowth,
                  growth.generation == generation,
                  current == growth.to,
                  abs(proposed.height - growth.from.height) <= 0.5,
                  now - growth.time < .milliseconds(300) {
            // Keep the taller fit when the next layout immediately returns to the pre-growth height.
            return false
        } else {
            lastGrowth = nil
        }
        return true
    }
}
