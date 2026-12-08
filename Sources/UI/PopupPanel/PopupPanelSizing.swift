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
    enum Decision: Equatable {
        case resize
        case retry(at: ContinuousClock.Instant)
        case keep
    }

    private struct Growth: Equatable {
        let fromHeight: CGFloat
        let toHeight: CGFloat
        let generation: Int
    }

    private var lastGrowth: Growth?
    private var retryDeadline: ContinuousClock.Instant?
    private var retriedGrowth: Growth?

    mutating func decision(from current: NSRect, to proposed: NSRect, generation: Int, now: ContinuousClock.Instant) -> Decision {
        if proposed.height > current.height + 0.5 {
            let growth = Growth(fromHeight: current.height, toHeight: proposed.height, generation: generation)
            if retriedGrowth != growth { retriedGrowth = nil }
            lastGrowth = growth
            retryDeadline = now + .milliseconds(300)
        } else if proposed.height < current.height - 0.5,
                  let growth = lastGrowth,
                  growth.generation == generation,
                  abs(current.height - growth.toHeight) <= 0.5,
                  abs(proposed.height - growth.fromHeight) <= 0.5,
                  let retryDeadline {
            if now < retryDeadline {
                // If the retry recreated the same cycle, don't start a repeating timer.
                return retriedGrowth == growth ? .keep : .retry(at: retryDeadline)
            }
            retriedGrowth = growth
            lastGrowth = nil
            self.retryDeadline = nil
        } else {
            lastGrowth = nil
            retryDeadline = nil
            retriedGrowth = nil
        }
        return .resize
    }
}
