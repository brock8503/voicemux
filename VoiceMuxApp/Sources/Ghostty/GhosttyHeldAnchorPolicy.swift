import Foundation

/// What a reconnect's restored place does on each change of its pane's terminal while it is held
/// (`GhosttyManagedSurface`).
///
/// The pane's program redraws, and tmux recaptures the pane, as the window goes back to this client's size, and
/// such a change can move the place's rows. A change that leaves them on screen needs nothing: looking for them
/// moves the live viewport a screen at a time, and each look reaches the screen for a frame, which blends with
/// the place into doubled text. So only a change that moved them, or dropped the viewport to the bottom, asks for
/// a search. Rows still awaited that turn up on screen settle the wait without one. The hold ends after `quiet`
/// without activity (a move, a find, or the history changing length, as a recapture does; not every change, so a
/// spinner redrawing in place doesn't keep it), at `limit`, after `maxReapplies` moves, on input, or when the
/// pane's scrolling stops moving its viewport. Time and the viewport's rows are passed in, so the owner searches and moves
/// the viewport, and tests drive it.
///
/// A search that found nothing isn't repeated until the viewport's offset or the history's length changes (an anchor
/// whose rows hold live text, a spinner line, is never found, and each search reads screens on main), and a hold
/// searches at most `maxSearches` times. A history rewritten in place (tmux's history full, so a recapture keeps its
/// length) can't be told by offset and length, so the owner reports the events that rewrite it (`historyRewritten`),
/// and nothing is skipped for `rewriteWindow` after one.
///
/// Found rows are stable once they haven't moved for `stableWindow` (`settleIfStable`): the last screen a reconnect
/// keeps over the pane gives way only then, so it never shows the place being put back.
struct GhosttyHeldAnchorPolicy {
    enum Release: String, Equatable {
        case input
        case notViewport = "not_viewport"
        case limit
        case quiet
        /// The hold searched `maxSearches` times: its rows are taken as not found, and the count stands.
        case searches
    }

    enum Decision: Equatable {
        /// The rows are where they were: nothing to do.
        case keep
        /// The rows moved, or the viewport dropped to the bottom: look for them and put them back.
        case search
        /// Rows still awaited are on screen already: the wait is settled, with nothing to move.
        case found
        /// The hold is over.
        case release(Release)
    }

    static let quiet: Duration = .milliseconds(1500)
    static let limit: Duration = .seconds(6)
    /// How many times a hold puts its rows back before it lets go: a place that keeps moving is lost anyway.
    static let maxReapplies = 10
    /// How long found rows stay where they are before they count as stable.
    static let stableWindow: Duration = .milliseconds(300)
    /// How many searches a hold runs before it takes its rows as not found.
    static let maxSearches = 20
    /// How long after a rewrite of the history is heard of that no search is skipped: the rewrite's own change can
    /// come after others that searched in vain meanwhile (a recapture takes a round trip to tmux).
    static let rewriteWindow: Duration = .seconds(2)

    let anchor: GhosttyKeptScrollAnchor
    let restoredAt: ContinuousClock.Instant
    /// When the hold last saw activity: the restore, a move, a find, or the history changing length. Quiet counts
    /// from here.
    private(set) var lastActivity: ContinuousClock.Instant
    /// The history's length at the last change, so a recapture (which changes it) counts as activity.
    private var total: UInt64
    /// Its rows haven't been found yet (the pane's history hasn't come back): quiet output doesn't end the hold
    /// then, only the limit, input or a scroll of the user's.
    private(set) var isAwaitingRows: Bool
    /// How many searches moved the viewport, which the cap counts and the release logs.
    private(set) var reapplied = 0
    /// How many changes asked for a search, moved or not.
    private(set) var searches = 0
    /// How many terminal changes the hold saw.
    private(set) var changes = 0
    /// How many searches were skipped: nothing had changed since one that found nothing.
    private(set) var skipped = 0
    /// The viewport's offset and the history's length after the last search, when it found nothing.
    private var fruitless: (offset: UInt64, total: UInt64)?
    /// Until when no search is skipped, after a rewrite of the history was heard of.
    private var rewrittenUntil: ContinuousClock.Instant?
    /// The rows are found but not yet stable: they moved, or were found, less than `stableWindow` ago.
    private(set) var isSettling: Bool
    /// When the rows last moved, or were found; the stable window counts from here.
    private var lastMove: ContinuousClock.Instant

    /// `total` is the terminal's rows, history and screen, at the restore.
    init(anchor: GhosttyKeptScrollAnchor, isAwaitingRows: Bool, total: UInt64, at now: ContinuousClock.Instant) {
        self.anchor = anchor
        restoredAt = now
        lastActivity = now
        self.total = total
        self.isAwaitingRows = isAwaitingRows
        // Rows the restore found are where it put them from now; rows too short to find have nothing to wait for.
        isSettling = anchor.isFindable && !isAwaitingRows
        lastMove = now
    }

    /// Whether the place is settled: its rows found and still for `stableWindow`, or none to find.
    var isStable: Bool { !isAwaitingRows && !isSettling }

    /// When the found rows become stable if they don't move again; nil when they are awaited or stable already.
    var stableDeadline: ContinuousClock.Instant? { isSettling ? lastMove + Self.stableWindow : nil }

    /// True once, when the found rows haven't moved for `stableWindow` by `now`.
    mutating func settleIfStable(at now: ContinuousClock.Instant) -> Bool {
        guard let stableDeadline, now >= stableDeadline else { return false }
        isSettling = false
        return true
    }

    /// The pane's terminal changed; `offset` is its viewport's top row and `total` its rows now, history and screen.
    /// `viewportRows` is read only when the decision needs it: never for a release, nor for rows too short to find.
    mutating func terminalChanged(
        sentInput: Bool,
        isViewport: Bool,
        isAtBottom: Bool,
        offset: UInt64,
        total: UInt64,
        at now: ContinuousClock.Instant,
        viewportRows: () -> [String]?
    ) -> Decision {
        changes += 1
        if total != self.total {
            self.total = total
            lastActivity = now
        }
        if sentInput { return .release(.input) }
        if !isViewport { return .release(.notViewport) }
        if now >= restoredAt + Self.limit || reapplied >= Self.maxReapplies { return .release(.limit) }
        if !isAwaitingRows, now - lastActivity >= Self.quiet { return .release(.quiet) }
        if !isAtBottom, !anchor.isFindable { return .keep }
        if !isAtBottom, Self.isShowing(anchor, in: viewportRows()) {
            guard isAwaitingRows else { return .keep }
            isAwaitingRows = false
            lastActivity = now
            startSettling(at: now)
            return .found
        }
        if let fruitless, fruitless.offset == offset, fruitless.total == total,
           rewrittenUntil.map({ now >= $0 }) ?? true {
            skipped += 1
            return .keep
        }
        if searches >= Self.maxSearches { return .release(.searches) }
        searches += 1
        return .search
    }

    /// A search asked for ran. `moved` says whether it moved the viewport, and `offset` is where it left it. True
    /// when this is the first time the rows were found, which settles a wait for them.
    @discardableResult
    mutating func searched(found: Bool, moved: Bool, offset: UInt64, at now: ContinuousClock.Instant) -> Bool {
        fruitless = found ? nil : (offset, total)
        if moved {
            reapplied += 1
            lastActivity = now
            lastMove = now
        }
        guard found, isAwaitingRows else { return false }
        isAwaitingRows = false
        lastActivity = now
        startSettling(at: now)
        return true
    }

    /// Something that can rewrite the pane's history in place happened (a clear, tmux's new size, a pause and
    /// recapture): the rows may be anywhere now, at the same offset and length, so no search is skipped for
    /// `rewriteWindow`.
    mutating func historyRewritten(at now: ContinuousClock.Instant) {
        fruitless = nil
        rewrittenUntil = now + Self.rewriteWindow
    }

    /// The awaited rows were found: they are stable once they stay put for `stableWindow` from now. Moves before
    /// that start the window again (`searched`); moves after it don't unsettle the place, whose last screen is gone.
    private mutating func startSettling(at now: ContinuousClock.Instant) {
        isSettling = true
        lastMove = now
    }

    /// Whether `rows`, a viewport top first, start with `anchor`'s rows, compared as the search compares them:
    /// without spaces or line breaks, so rows wrapped at another width still match; or with most of them, row by row
    /// (`GhosttyKeptScrollAnchor.rowsMostlyMatch`), so a status row rewritten in place leaves the place showing.
    static func isShowing(_ anchor: GhosttyKeptScrollAnchor, in rows: [String]?) -> Bool {
        guard let rows else { return false }
        let key = GhosttyKeptScrollAnchor.normalized(anchor.topRows.joined())
        guard !key.isEmpty else { return false }
        var shown = ""
        for row in rows where shown.count < key.count {
            shown += GhosttyKeptScrollAnchor.normalized(row)
        }
        return shown.hasPrefix(key) || anchor.rowsMostlyMatch(rows, at: 0)
    }
}
