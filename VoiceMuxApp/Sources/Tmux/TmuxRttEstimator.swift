import Foundation

/// The round trip to tmux, from how long tmux takes to answer the keys sent to it: the median of the last eight
/// answers, so one slow answer (a busy pane, a retransmit) doesn't move it. GhosttyKit's local echo prediction
/// guesses typed keys once this is 30 ms or more, and gives up on a guess after twice this plus a margin.
struct TmuxRttEstimator {
    static let sampleCount = 8

    private var samples: [UInt32] = []

    mutating func record(_ sample: Duration) {
        if samples.count == Self.sampleCount { samples.removeFirst() }
        samples.append(Self.milliseconds(sample))
    }

    /// Nil until the first answer.
    var medianMilliseconds: UInt32? {
        guard !samples.isEmpty else { return nil }
        let sorted = samples.sorted()
        let middle = sorted.count / 2
        guard sorted.count.isMultiple(of: 2) else { return sorted[middle] }
        return UInt32((UInt64(sorted[middle - 1]) + UInt64(sorted[middle])) / 2)
    }

    private static func milliseconds(_ duration: Duration) -> UInt32 {
        let (seconds, attoseconds) = duration.components
        guard seconds >= 0 else { return 0 }
        let (whole, overflow) = seconds.multipliedReportingOverflow(by: 1_000)
        guard !overflow else { return .max }
        let ms = whole + attoseconds / 1_000_000_000_000_000
        return UInt32(clamping: ms)
    }
}

/// When the controller expires GhosttyKit's guesses at typed keys. A guess whose echo never comes (a password prompt
/// that doesn't echo) must go without any output to prompt it, so while guesses may be pending a timer asks GhosttyKit
/// to drop the overdue ones, and the panes typed into are redrawn when it did.
struct TmuxPredictionExpiry {
    /// GhosttyKit guesses nothing below this round trip (`prediction_min_rtt_ms`).
    static let minimumRttMilliseconds: UInt32 = 30

    /// Well inside the 2 x RTT + 50 ms a guess lives.
    static let interval: Duration = .milliseconds(50)

    private(set) var panes: Set<TmuxPaneID> = []

    var isRunning: Bool { !panes.isEmpty }

    /// A key went to `pane`. `predicting` is whether GhosttyKit may have guessed it (prediction on, round trip long
    /// enough). Returns whether the timer must start.
    mutating func keySent(to pane: TmuxPaneID, predicting: Bool) -> Bool {
        guard predicting else { return false }
        let wasIdle = panes.isEmpty
        panes.insert(pane)
        return wasIdle
    }

    /// One expiry pass's result. Returns the panes to redraw; with nothing pending the timer stops.
    mutating func ticked(changed: Bool, pending: Bool) -> Set<TmuxPaneID> {
        let redraw = changed ? panes : []
        if !pending { panes.removeAll() }
        return redraw
    }

    /// Prediction was turned off or the client went: every pane typed into is redrawn without its guesses.
    mutating func stop() -> Set<TmuxPaneID> {
        defer { panes.removeAll() }
        return panes
    }
}
