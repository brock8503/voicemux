import Foundation

/// When a pane's held frame gives way to its live terminal after a full redraw.
///
/// A resize, or a pane switch that resizes, makes full-screen programs (Claude Code, say) clear and reprint
/// their screen, and every frame of that would show. The pane holds its last good frame over the terminal
/// instead, and lets it go once output has been quiet for `quietWindow`, after `cap` at most, or as soon as
/// the user types. Ordinary output never starts a hold. Time is passed in, so the owner schedules the
/// `deadline` and tests drive it.
struct GhosttyRedrawSettle {
    enum Cause: String, Equatable {
        case resize
        case paneSwitch = "pane_switch"
    }

    enum Ending: String, Equatable {
        case quiet
        case cap
        case input
        /// The app left the foreground, where a suspended app couldn't run the cap.
        case inactive
    }

    struct Summary: Equatable {
        let cause: Cause
        let ending: Ending
        let duration: Duration
        let outputs: Int
    }

    static let quietWindow: Duration = .milliseconds(120)
    static let cap: Duration = .milliseconds(500)

    private var start: ContinuousClock.Instant?
    private var cause: Cause = .resize
    /// The resize or output the quiet window counts from.
    private var lastActivity: ContinuousClock.Instant?
    private var outputs = 0

    var isHolding: Bool { start != nil }

    /// When the hold ends if nothing more happens: a quiet window after the last resize or output, or the cap.
    var deadline: ContinuousClock.Instant? {
        guard let start, let lastActivity else { return nil }
        return min(lastActivity + Self.quietWindow, start + Self.cap)
    }

    /// Holds from a resize or a pane switch. True when this starts a hold, so its frame should be taken; a
    /// resize during a hold keeps the frame and start it has, and waits for quiet again. Nothing holds while the
    /// app isn't active: nobody sees the redraw, and a suspended app couldn't end the hold at its cap.
    @discardableResult
    mutating func begin(_ cause: Cause, at now: ContinuousClock.Instant, isSceneActive: Bool = true) -> Bool {
        guard isSceneActive else { return false }
        lastActivity = now
        guard start == nil else { return false }
        start = now
        self.cause = cause
        outputs = 0
        return true
    }

    /// The pane's terminal changed. Only a hold counts it; ordinary output never starts one.
    mutating func noteOutput(at now: ContinuousClock.Instant) {
        guard isHolding else { return }
        outputs += 1
        lastActivity = now
    }

    /// Typing shows the live terminal at once, so the hold never delays an echo.
    mutating func noteInput(at now: ContinuousClock.Instant) -> Summary? {
        end(.input, at: now)
    }

    /// The app left the foreground: the hold ends at once.
    mutating func endForInactiveScene(at now: ContinuousClock.Instant) -> Summary? {
        end(.inactive, at: now)
    }

    /// Ends the hold once its deadline has passed.
    mutating func expire(at now: ContinuousClock.Instant) -> Summary? {
        guard let start, let deadline, now >= deadline else { return nil }
        return end(now >= start + Self.cap ? .cap : .quiet, at: now)
    }

    private mutating func end(_ ending: Ending, at now: ContinuousClock.Instant) -> Summary? {
        guard let start else { return nil }
        let summary = Summary(cause: cause, ending: ending, duration: now - start, outputs: outputs)
        self.start = nil
        lastActivity = nil
        return summary
    }
}
