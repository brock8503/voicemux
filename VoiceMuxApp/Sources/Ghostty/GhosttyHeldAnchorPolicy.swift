import Foundation

/// What a reconnect's restored place does on each change of its pane's terminal while it is held
/// (`GhosttyManagedSurface`).
///
/// The pane's program redraws, and tmux recaptures the pane, as the window goes back to this client's size, and
/// such a change can move the place's rows. A change that leaves them on screen needs nothing: looking for them
/// moves the live viewport a screen at a time, and each look reaches the screen for a frame, which blends with
/// the place into doubled text. So only a change that moved them, or dropped the viewport to the bottom, asks for
/// a search. The hold ends after `quiet` without a move (counted from the last move, not the last change, so a
/// spinner that never stops doesn't keep it), at `limit`, after `maxReapplies` moves, on input, or when the pane's
/// scrolling stops moving its viewport. Time and the viewport's rows are passed in, so the owner searches and moves
/// the viewport, and tests drive it.
struct GhosttyHeldAnchorPolicy {
    enum Release: String, Equatable {
        case input
        case notViewport = "not_viewport"
        case limit
        case quiet
    }

    enum Decision: Equatable {
        /// The rows are where they were: nothing to do.
        case keep
        /// The rows moved, or the viewport dropped to the bottom: look for them and put them back.
        case search
        /// The hold is over.
        case release(Release)
    }

    static let quiet: Duration = .milliseconds(1500)
    static let limit: Duration = .seconds(6)
    /// How many times a hold puts its rows back before it lets go: a place that keeps moving is lost anyway.
    static let maxReapplies = 10

    let anchor: GhosttyKeptScrollAnchor
    let restoredAt: ContinuousClock.Instant
    /// When a search last moved the viewport, or the restore; quiet counts from here.
    private(set) var lastMove: ContinuousClock.Instant
    /// Its rows haven't been found yet (the pane's history hasn't come back): quiet output doesn't end the hold
    /// then, only the limit, input or a scroll of the user's.
    private(set) var isAwaitingRows: Bool
    /// How many searches moved the viewport, which the cap counts and the release logs.
    private(set) var reapplied = 0
    /// How many changes asked for a search, moved or not.
    private(set) var searches = 0

    init(anchor: GhosttyKeptScrollAnchor, isAwaitingRows: Bool, at now: ContinuousClock.Instant) {
        self.anchor = anchor
        restoredAt = now
        lastMove = now
        self.isAwaitingRows = isAwaitingRows
    }

    /// The pane's terminal changed. `viewportRows` is read only when the decision needs it: never for a release,
    /// nor for rows too short to find.
    mutating func terminalChanged(
        sentInput: Bool,
        isViewport: Bool,
        isAtBottom: Bool,
        at now: ContinuousClock.Instant,
        viewportRows: () -> [String]?
    ) -> Decision {
        if sentInput { return .release(.input) }
        if !isViewport { return .release(.notViewport) }
        if now >= restoredAt + Self.limit || reapplied >= Self.maxReapplies { return .release(.limit) }
        if !isAwaitingRows, now - lastMove >= Self.quiet { return .release(.quiet) }
        if !isAtBottom, !anchor.isFindable || Self.isShowing(anchor, in: viewportRows()) { return .keep }
        searches += 1
        return .search
    }

    /// A search asked for ran. `moved` says whether it moved the viewport. True when this is the first time the
    /// rows were found, which settles a wait for them.
    @discardableResult
    mutating func searched(found: Bool, moved: Bool, at now: ContinuousClock.Instant) -> Bool {
        if moved {
            reapplied += 1
            lastMove = now
        }
        guard found, isAwaitingRows else { return false }
        isAwaitingRows = false
        return true
    }

    /// Whether `rows`, a viewport top first, start with `anchor`'s rows, compared as the search compares them:
    /// without spaces or line breaks, so rows wrapped at another width still match.
    static func isShowing(_ anchor: GhosttyKeptScrollAnchor, in rows: [String]?) -> Bool {
        guard let rows else { return false }
        let key = GhosttyKeptScrollAnchor.normalized(anchor.topRows.joined())
        guard !key.isEmpty else { return false }
        var shown = ""
        for row in rows where shown.count < key.count {
            shown += GhosttyKeptScrollAnchor.normalized(row)
        }
        return shown.hasPrefix(key)
    }
}
