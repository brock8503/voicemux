import Foundation

#if DEBUG
/// For the redraw tests (DEBUG, under UI testing): how far the top row a scrolled-up pane showed moved across a
/// full clear and the reprint after it, which a later phase holds to 0 (`redraw.position`).
///
/// While the pane is scrolled up, its top rows are kept whenever its offset changes; a clear shows as the history
/// shrinking. The clear is measured once the history is back to what it held (the reprint is done), or after
/// `cap` when it never is. The owner reads the rows and schedules the measurement, so time and text come in.
struct GhosttyRedrawPositionProbe {
    /// A clear being reprinted: the rows the pane showed before it, and where it was.
    struct Clear: Equatable {
        let id: Int
        let topRows: [String]
        let rowsAboveBottom: UInt64
        let total: UInt64
        let at: ContinuousClock.Instant
        var isRegained = false
    }

    enum Step: Equatable {
        case none
        /// The pane is scrolled up at another offset: keep its top rows.
        case capture
        /// A clear started; measure it after `cap` if the history doesn't come back first.
        case cleared(Int)
        /// The history is back: measure the clear now.
        case regained(Int)
    }

    /// How many top rows are kept, so a row that moved up a little is still found on screen.
    static let rowCount = 3
    /// How long after a clear it is measured when its history never comes back, in seconds.
    static let cap: TimeInterval = 5

    private(set) var topRows: [String] = []
    private var capturedOffset: UInt64?
    private(set) var clear: Clear?
    private var clears = 0

    mutating func observe(
        from old: GhosttySurfaceScrollState,
        to new: GhosttySurfaceScrollState,
        at now: ContinuousClock.Instant
    ) -> Step {
        if var clear {
            guard !clear.isRegained, new.total >= clear.total else { return .none }
            clear.isRegained = true
            self.clear = clear
            return .regained(clear.id)
        }
        if new.total < old.total, capturedOffset != nil, !topRows.isEmpty {
            clears += 1
            clear = Clear(id: clears, topRows: topRows, rowsAboveBottom: old.rowsAboveBottom, total: old.total, at: now)
            return .cleared(clears)
        }
        guard new.rowsAboveBottom > 0 else {
            topRows = []
            capturedOffset = nil
            return .none
        }
        return new.offset == capturedOffset ? .none : .capture
    }

    mutating func capture(_ rows: [String], offset: UInt64) {
        topRows = Array(rows.prefix(Self.rowCount))
        capturedOffset = offset
    }

    /// Ends clear `id`, if it is the one being reprinted, and returns it.
    mutating func finish(_ id: Int) -> Clear? {
        guard let clear, clear.id == id else { return nil }
        self.clear = nil
        topRows = []
        capturedOffset = nil
        return clear
    }

    /// The rows `topRows`' text moved down the screen to reach `rows` (negative up), the nearest match of any of
    /// them; nil when none is on screen. Blank rows don't count.
    static func moved(from topRows: [String], to rows: [String]) -> Int? {
        var best: Int?
        for (index, row) in topRows.enumerated() where !row.isEmpty {
            for (shown, text) in rows.enumerated() where text == row {
                let moved = shown - index
                if best.map({ abs(moved) < abs($0) }) ?? true { best = moved }
            }
        }
        return best
    }
}
#endif
