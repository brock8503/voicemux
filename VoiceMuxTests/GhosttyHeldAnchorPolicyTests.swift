import XCTest

@testable import VoiceMux

/// The held reconnect place's decisions, driven the way `GhosttyManagedSurface.followHeldAnchor` drives them, over
/// a fake pane: rows of history, a viewport at an offset, and a search that counts its looks.
@MainActor
final class GhosttyHeldAnchorPolicyTests: XCTestCase {
    private let start = ContinuousClock.now
    private func at(_ ms: Int) -> ContinuousClock.Instant { start + .milliseconds(ms) }

    /// A pane of `history` rows with a viewport `screen` rows tall at `offset`.
    private struct FakePane {
        var history: [String]
        var offset: Int
        let screen = 10
        var moves = 0
        var searches = 0
        var reads = 0

        var maxRow: Int { history.count - screen }
        var total: UInt64 { UInt64(history.count) }
        var isAtBottom: Bool { offset >= maxRow }
        var viewport: [String] { Array(history[offset..<min(history.count, offset + screen)]) }

        mutating func readViewport() -> [String] {
            reads += 1
            return viewport
        }

        mutating func move(to row: Int) {
            guard row != offset else { return }
            offset = row
            moves += 1
        }

        /// The row nearest the viewport whose text starts the anchor's.
        mutating func search(_ anchor: GhosttyKeptScrollAnchor) -> Int? {
            searches += 1
            let key = anchor.topRows.first ?? ""
            let found = history.indices.filter { history[$0] == key }
            return found.min { abs($0 - offset) < abs($1 - offset) }
        }
    }

    private static func history(_ count: Int, from first: Int = 0) -> [String] {
        (first..<(first + count)).map { "history line number \($0)" }
    }

    private static func anchor(at row: Int, of pane: FakePane) -> GhosttyKeptScrollAnchor {
        GhosttyKeptScrollAnchor(
            position: .rowsAboveBottom(UInt64(pane.maxRow - row), cellOffset: 0),
            topRows: Array(pane.history[row..<(row + GhosttyKeptScrollAnchor.rowCount)])
        )
    }

    /// One terminal change as the surface handles it: the decision, then, when asked, the search and the move.
    @discardableResult
    private func change(
        _ policy: inout GhosttyHeldAnchorPolicy,
        _ pane: inout FakePane,
        at now: ContinuousClock.Instant,
        sentInput: Bool = false
    ) -> GhosttyHeldAnchorPolicy.Decision {
        let decision = policy.terminalChanged(
            sentInput: sentInput, isViewport: true, isAtBottom: pane.isAtBottom, offset: UInt64(pane.offset),
            total: pane.total, at: now
        ) { pane.readViewport() }
        guard decision == .search else { return decision }
        let before = pane.offset
        let found = pane.search(policy.anchor)
        if let found { pane.move(to: found) }
        policy.searched(found: found != nil, moved: pane.offset != before, offset: UInt64(pane.offset), at: now)
        return decision
    }

    /// The bug: a spinner changes the terminal a dozen times a second, and each change looked for rows that were on
    /// screen already, moving the live viewport to look. Rows on screen need no search and no move.
    func testSpinnerChangesWithTheRowsOnScreenNeitherSearchNorMove() {
        var pane = FakePane(history: Self.history(600), offset: 300)
        var policy = GhosttyHeldAnchorPolicy(anchor: Self.anchor(at: 300, of: pane), isAwaitingRows: false, total: 600, at: at(0))
        for index in 0..<50 {
            pane.history[pane.history.count - 1] = "spinner \(index % 4)"
            XCTAssertEqual(change(&policy, &pane, at: at(80 * index / 3)), .keep, "change \(index)")
        }
        XCTAssertEqual(pane.moves, 0)
        XCTAssertEqual(pane.searches, 0)
        XCTAssertEqual(policy.searches, 0)
        XCTAssertEqual(policy.reapplied, 0)
        XCTAssertEqual(pane.offset, 300)
    }

    /// Rows a change shifted (history printed above them) are searched for and put back once; the changes after
    /// that find them on screen.
    func testRowsThatShiftOnceMoveOnce() {
        var pane = FakePane(history: Self.history(600), offset: 300)
        var policy = GhosttyHeldAnchorPolicy(anchor: Self.anchor(at: 300, of: pane), isAwaitingRows: false, total: 600, at: at(0))
        change(&policy, &pane, at: at(50))
        pane.history.insert(contentsOf: Self.history(7, from: 10_000), at: 0)
        XCTAssertEqual(change(&policy, &pane, at: at(100)), .search)
        for ms in stride(from: 150, through: 1200, by: 50) {
            XCTAssertEqual(change(&policy, &pane, at: at(ms)), .keep)
        }
        XCTAssertEqual(pane.moves, 1)
        XCTAssertEqual(pane.searches, 1)
        XCTAssertEqual(policy.reapplied, 1)
        XCTAssertEqual(pane.offset, 307)
        XCTAssertEqual(pane.viewport.first, "history line number 300")
    }

    /// A change that sends the viewport to the bottom asks for a search, even with nothing else moved.
    func testADropToTheBottomIsSearched() {
        var pane = FakePane(history: Self.history(600), offset: 300)
        var policy = GhosttyHeldAnchorPolicy(anchor: Self.anchor(at: 300, of: pane), isAwaitingRows: false, total: 600, at: at(0))
        pane.offset = pane.maxRow
        XCTAssertEqual(change(&policy, &pane, at: at(100)), .search)
        XCTAssertEqual(pane.offset, 300)
        XCTAssertEqual(policy.reapplied, 1)
    }

    /// Quiet counts from the last move, not the last change: a spinner that never stops doesn't keep the hold to its
    /// limit.
    func testQuietCountsFromTheLastMoveNotTheLastChange() {
        var pane = FakePane(history: Self.history(600), offset: 300)
        var policy = GhosttyHeldAnchorPolicy(anchor: Self.anchor(at: 300, of: pane), isAwaitingRows: false, total: 600, at: at(0))
        for ms in stride(from: 80, to: 1500, by: 80) {
            XCTAssertEqual(change(&policy, &pane, at: at(ms)), .keep)
        }
        pane.history.insert("shifted", at: 0)
        XCTAssertEqual(change(&policy, &pane, at: at(1450)), .search)
        XCTAssertEqual(change(&policy, &pane, at: at(2949)), .keep, "1.5 s after the move hasn't passed")
        XCTAssertEqual(change(&policy, &pane, at: at(2950)), .release(.quiet))
    }

    /// Rows still to come (the history isn't back) hold past the quiet time, to the limit.
    func testRowsStillToComeHoldToTheLimit() {
        var pane = FakePane(history: Self.history(600), offset: 300)
        let anchor = GhosttyKeptScrollAnchor(
            position: .rowsAboveBottom(290, cellOffset: 0), topRows: ["not back yet", "a", "b"]
        )
        var policy = GhosttyHeldAnchorPolicy(anchor: anchor, isAwaitingRows: true, total: 600, at: at(0))
        XCTAssertEqual(change(&policy, &pane, at: at(3000)), .search)
        XCTAssertTrue(policy.isAwaitingRows)
        XCTAssertEqual(change(&policy, &pane, at: at(5000)), .keep, "nothing changed since the search found nothing")
        pane.history.append("printed")
        XCTAssertEqual(change(&policy, &pane, at: at(5999)), .search)
        XCTAssertEqual(change(&policy, &pane, at: at(6000)), .release(.limit))
        XCTAssertEqual(pane.moves, 0)
        XCTAssertEqual(pane.searches, 2)
    }

    /// Rows that come back are found once, and settle the wait.
    func testRowsThatComeBackAreFoundOnce() {
        var pane = FakePane(history: Self.history(600), offset: 300)
        let anchor = GhosttyKeptScrollAnchor(
            position: .rowsAboveBottom(290, cellOffset: 0), topRows: ["late line", "x", "y"]
        )
        var policy = GhosttyHeldAnchorPolicy(anchor: anchor, isAwaitingRows: true, total: 600, at: at(0))
        XCTAssertEqual(change(&policy, &pane, at: at(100)), .search)
        // A recapture brings the history back, with a line more.
        pane.history[200] = "late line"
        pane.history.append("printed")
        let decision = policy.terminalChanged(
            sentInput: false, isViewport: true, isAtBottom: false, offset: UInt64(pane.offset), total: pane.total,
            at: at(200)
        ) { pane.readViewport() }
        XCTAssertEqual(decision, .search)
        XCTAssertTrue(policy.searched(found: true, moved: true, offset: 200, at: at(200)), "the first find settles the wait")
        XCTAssertFalse(policy.isAwaitingRows)
        XCTAssertFalse(policy.searched(found: true, moved: false, offset: 200, at: at(300)), "a later find doesn't again")
    }

    /// However often the rows move, a hold puts them back at most `maxReapplies` times, then lets go.
    func testReapplicationsAreCapped() {
        var pane = FakePane(history: Self.history(600), offset: 300)
        var policy = GhosttyHeldAnchorPolicy(anchor: Self.anchor(at: 300, of: pane), isAwaitingRows: false, total: 600, at: at(0))
        var decisions: [GhosttyHeldAnchorPolicy.Decision] = []
        for index in 0..<20 {
            pane.history.insert("shifted \(index)", at: 0)
            decisions.append(change(&policy, &pane, at: at(100 * (index + 1))))
        }
        XCTAssertEqual(GhosttyHeldAnchorPolicy.maxReapplies, 10)
        XCTAssertEqual(decisions.prefix(10), ArraySlice(repeating: .search, count: 10))
        XCTAssertEqual(decisions[10], .release(.limit))
        XCTAssertEqual(pane.moves, 10)
        XCTAssertEqual(policy.reapplied, 10)
    }

    func testInputAndLeavingViewportScrollingRelease() {
        var pane = FakePane(history: Self.history(600), offset: 300)
        var policy = GhosttyHeldAnchorPolicy(anchor: Self.anchor(at: 300, of: pane), isAwaitingRows: false, total: 600, at: at(0))
        XCTAssertEqual(change(&policy, &pane, at: at(100), sentInput: true), .release(.input))
        let decision = policy.terminalChanged(
            sentInput: false, isViewport: false, isAtBottom: false, offset: UInt64(pane.offset), total: pane.total,
            at: at(100)
        ) { pane.readViewport() }
        XCTAssertEqual(decision, .release(.notViewport))
        XCTAssertEqual(pane.reads, 0, "a release reads no rows")
    }

    /// Rows too short to find again are never searched for; only a drop to the bottom puts the count back.
    func testUnfindableRowsAreNeverRead() {
        var pane = FakePane(history: Self.history(600), offset: 300)
        let anchor = GhosttyKeptScrollAnchor(position: .rowsAboveBottom(290, cellOffset: 0), topRows: ["$", "", ""])
        var policy = GhosttyHeldAnchorPolicy(anchor: anchor, isAwaitingRows: false, total: 600, at: at(0))
        XCTAssertEqual(change(&policy, &pane, at: at(100)), .keep)
        XCTAssertEqual(pane.reads, 0)
        pane.offset = pane.maxRow
        let decision = policy.terminalChanged(
            sentInput: false, isViewport: true, isAtBottom: true, offset: UInt64(pane.offset), total: pane.total,
            at: at(200)
        ) { pane.readViewport() }
        XCTAssertEqual(decision, .search)
    }

    /// Rows still awaited that turn up on screen without a search (the restore couldn't read them, or a recapture
    /// put them at the restored count) settle the wait at once, instead of holding the last screen to the limit.
    func testAwaitedRowsAlreadyOnScreenSettleWithoutASearch() {
        var pane = FakePane(history: Self.history(600), offset: 300)
        var policy = GhosttyHeldAnchorPolicy(anchor: Self.anchor(at: 300, of: pane), isAwaitingRows: true, total: 600, at: at(0))
        XCTAssertEqual(change(&policy, &pane, at: at(100)), .found)
        XCTAssertFalse(policy.isAwaitingRows)
        XCTAssertEqual(change(&policy, &pane, at: at(200)), .keep, "found once")
        XCTAssertEqual(pane.searches, 0)
        XCTAssertEqual(pane.moves, 0)
        XCTAssertEqual(change(&policy, &pane, at: at(1599)), .keep, "quiet counts from the find")
        XCTAssertEqual(change(&policy, &pane, at: at(1600)), .release(.quiet))
    }

    /// A change of the history's length (a recapture) counts as activity, so quiet waits for it to pass; a spinner
    /// redrawing in place doesn't.
    func testAHistoryLengthChangeDelaysQuiet() {
        var pane = FakePane(history: Self.history(600), offset: 300)
        var policy = GhosttyHeldAnchorPolicy(anchor: Self.anchor(at: 300, of: pane), isAwaitingRows: false, total: 600, at: at(0))
        XCTAssertEqual(change(&policy, &pane, at: at(800)), .keep)
        pane.history.append("printed below")
        XCTAssertEqual(change(&policy, &pane, at: at(1400)), .keep)
        XCTAssertEqual(change(&policy, &pane, at: at(1600)), .keep, "the history changed 0.2 s ago")
        XCTAssertEqual(change(&policy, &pane, at: at(2899)), .keep)
        XCTAssertEqual(change(&policy, &pane, at: at(2900)), .release(.quiet))
        XCTAssertEqual(pane.moves, 0)
        XCTAssertEqual(policy.changes, 5)
    }

    // MARK: Stable window

    /// Rows the changes keep moving are put back each time, and the place is stable, so the last screen kept over it
    /// can give way, only once they have stayed where they are for `stableWindow` after the last move: a spinner
    /// meanwhile doesn't delay it.
    func testRowsThatMoveThreeTimesAreStableAWindowAfterTheLastMove() {
        var pane = FakePane(history: Self.history(600), offset: 300)
        var policy = GhosttyHeldAnchorPolicy(anchor: Self.anchor(at: 300, of: pane), isAwaitingRows: false, total: 600, at: at(0))
        XCTAssertFalse(policy.isStable, "found at the restore, but not still yet")
        XCTAssertEqual(policy.stableDeadline, at(300))
        for (index, ms) in [100, 200, 300].enumerated() {
            pane.history.insert("shifted \(index)", at: 0)
            XCTAssertEqual(change(&policy, &pane, at: at(ms)), .search)
            XCTAssertFalse(policy.settleIfStable(at: at(ms)), "stable while the rows moved at \(ms) ms")
        }
        var settledAt: Int?
        for ms in stride(from: 340, through: 1000, by: 20) {
            pane.history[pane.history.count - 1] = "spinner \(ms)"
            XCTAssertEqual(change(&policy, &pane, at: at(ms)), .keep)
            if policy.settleIfStable(at: at(ms)) {
                XCTAssertNil(settledAt, "settled twice")
                settledAt = ms
            }
        }
        XCTAssertEqual(policy.reapplied, 3)
        XCTAssertEqual(pane.moves, 3)
        XCTAssertEqual(settledAt, 600, "300 ms after the last move")
        XCTAssertTrue(policy.isStable)
        XCTAssertNil(policy.stableDeadline)
    }

    /// The deadline is exact: a check just before it doesn't settle, one at it does, once.
    func testStableSettlesOnceAtItsDeadline() {
        var pane = FakePane(history: Self.history(600), offset: 300)
        var policy = GhosttyHeldAnchorPolicy(anchor: Self.anchor(at: 300, of: pane), isAwaitingRows: false, total: 600, at: at(0))
        pane.history.insert("shifted", at: 0)
        XCTAssertEqual(change(&policy, &pane, at: at(150)), .search)
        XCTAssertEqual(policy.stableDeadline, at(450))
        XCTAssertFalse(policy.settleIfStable(at: at(449)))
        XCTAssertTrue(policy.settleIfStable(at: at(450)))
        XCTAssertFalse(policy.settleIfStable(at: at(500)), "settled again")
    }

    /// Rows still awaited aren't stable; once found (on screen here, with no search) they are a window later.
    func testAwaitedRowsAreStableAWindowAfterTheyAreFound() {
        var pane = FakePane(history: Self.history(600), offset: 300)
        var policy = GhosttyHeldAnchorPolicy(anchor: Self.anchor(at: 300, of: pane), isAwaitingRows: true, total: 600, at: at(0))
        XCTAssertFalse(policy.isStable)
        XCTAssertNil(policy.stableDeadline, "awaited rows have no deadline")
        XCTAssertFalse(policy.settleIfStable(at: at(400)))
        XCTAssertEqual(change(&policy, &pane, at: at(500)), .found)
        XCTAssertFalse(policy.isStable)
        XCTAssertEqual(policy.stableDeadline, at(800))
        XCTAssertTrue(policy.settleIfStable(at: at(800)))
        XCTAssertTrue(policy.isStable)
    }

    /// A place the count alone restores (rows too short to find) has nothing to wait for.
    func testUnfindableRowsAreStableAtOnce() {
        let anchor = GhosttyKeptScrollAnchor(position: .rowsAboveBottom(290, cellOffset: 0), topRows: ["$", "", ""])
        let policy = GhosttyHeldAnchorPolicy(anchor: anchor, isAwaitingRows: false, total: 600, at: at(0))
        XCTAssertTrue(policy.isStable)
        XCTAssertNil(policy.stableDeadline)
    }

    // MARK: Search capping

    /// An anchor whose rows hold live text (a spinner line within them, the user scrolled up only a little) is never
    /// found again. A search that found nothing isn't repeated while the viewport's offset and the history's length
    /// stay as they were: each would read up to a few dozen screens on main a dozen times a second, for nothing.
    func testASearchThatFoundNothingIsntRepeatedUntilTheScrollStateChanges() {
        var pane = FakePane(history: Self.history(600), offset: 300)
        var policy = GhosttyHeldAnchorPolicy(anchor: Self.anchor(at: 300, of: pane), isAwaitingRows: false, total: 600, at: at(0))
        var decisions: [GhosttyHeldAnchorPolicy.Decision] = []
        for index in 1...30 {
            // The spinner redraws the anchor's rows in place, so neither the screen nor the search finds them.
            pane.history[300] = "spinner row \(index)"
            pane.history[301] = "spinner \(index)"
            decisions.append(change(&policy, &pane, at: at(40 * index)))
        }
        XCTAssertEqual(decisions.first, .search)
        XCTAssertEqual(decisions.dropFirst(), ArraySlice(repeating: .keep, count: 29))
        XCTAssertEqual(pane.searches, 1)
        XCTAssertEqual(policy.searches, 1)
        XCTAssertEqual(policy.skipped, 29)
        pane.history.append("a recapture's line")
        XCTAssertEqual(change(&policy, &pane, at: at(1300)), .search, "the history changed length")
        XCTAssertEqual(change(&policy, &pane, at: at(1340)), .keep)
        XCTAssertEqual(pane.searches, 2)
    }

    /// A search that found the rows doesn't stop the next one: the skip is only for one that found nothing.
    func testAFoundSearchDoesntSkipTheNext() {
        var pane = FakePane(history: Self.history(600), offset: 300)
        var policy = GhosttyHeldAnchorPolicy(anchor: Self.anchor(at: 300, of: pane), isAwaitingRows: false, total: 600, at: at(0))
        pane.offset = 310
        XCTAssertEqual(change(&policy, &pane, at: at(100)), .search)
        XCTAssertEqual(pane.offset, 300)
        pane.offset = 310
        XCTAssertEqual(change(&policy, &pane, at: at(200)), .search)
        XCTAssertEqual(policy.skipped, 0)
    }

    /// tmux's history is full, so a recapture rewrites it in place at the same length, with the viewport at the same
    /// offset: the skip can't tell. Awaited rows that come back off screen that way are searched for once the
    /// surface hears of the rewrite (a clear, tmux's size, a pause and recapture), including by a change that comes
    /// after a stale one already searched again, for `rewriteWindow`.
    func testRowsRewrittenInPlaceAtTheSameLengthAreSearchedOnceARewriteIsHeardOf() {
        var pane = FakePane(history: Self.history(600), offset: 300)
        let anchor = GhosttyKeptScrollAnchor(
            position: .rowsAboveBottom(290, cellOffset: 0), topRows: ["late line", "x", "y"]
        )
        var policy = GhosttyHeldAnchorPolicy(anchor: anchor, isAwaitingRows: true, total: 600, at: at(0))
        XCTAssertEqual(change(&policy, &pane, at: at(100)), .search)
        pane.history[200] = "late line"
        XCTAssertEqual(change(&policy, &pane, at: at(200)), .keep, "a same-length rewrite isn't seen on its own")
        XCTAssertTrue(policy.isAwaitingRows)

        policy.historyRewritten(at: at(250))
        pane.history[200] = "still old"
        XCTAssertEqual(change(&policy, &pane, at: at(260)), .search, "a change from before the recapture")
        XCTAssertTrue(policy.isAwaitingRows)
        pane.history[200] = "late line"
        XCTAssertEqual(change(&policy, &pane, at: at(400)), .search, "the recapture's change was skipped")
        XCTAssertFalse(policy.isAwaitingRows, "the rows weren't found")
        XCTAssertEqual(pane.offset, 200)
        XCTAssertEqual(pane.searches, 3)
    }

    /// Past the rewrite window, a search that found nothing is skipped again while nothing changes.
    func testTheSkipComesBackAfterTheRewriteWindow() {
        var pane = FakePane(history: Self.history(600), offset: 300)
        let anchor = GhosttyKeptScrollAnchor(
            position: .rowsAboveBottom(290, cellOffset: 0), topRows: ["never there", "a", "b"]
        )
        var policy = GhosttyHeldAnchorPolicy(anchor: anchor, isAwaitingRows: true, total: 600, at: at(0))
        policy.historyRewritten(at: at(0))
        XCTAssertEqual(change(&policy, &pane, at: at(100)), .search)
        XCTAssertEqual(change(&policy, &pane, at: at(200)), .search, "inside the window")
        let after = GhosttyHeldAnchorPolicy.rewriteWindow / .milliseconds(1)
        XCTAssertEqual(change(&policy, &pane, at: at(Int(after))), .keep)
        XCTAssertEqual(pane.searches, 2)
    }

    /// However often the scroll state changes, a hold searches at most `maxSearches` times, then lets go as not
    /// found (the count stands).
    func testSearchesAreCappedPerHold() {
        var pane = FakePane(history: Self.history(600), offset: 300)
        let anchor = GhosttyKeptScrollAnchor(
            position: .rowsAboveBottom(290, cellOffset: 0), topRows: ["never there", "a", "b"]
        )
        var policy = GhosttyHeldAnchorPolicy(anchor: anchor, isAwaitingRows: true, total: 600, at: at(0))
        var decisions: [GhosttyHeldAnchorPolicy.Decision] = []
        for index in 0..<25 {
            pane.history.append("streamed \(index)")
            decisions.append(change(&policy, &pane, at: at(100 * (index + 1))))
        }
        XCTAssertEqual(GhosttyHeldAnchorPolicy.maxSearches, 20)
        XCTAssertEqual(decisions.prefix(20), ArraySlice(repeating: .search, count: 20))
        XCTAssertEqual(decisions[20], .release(.searches))
        XCTAssertEqual(pane.searches, 20)
        XCTAssertTrue(policy.isAwaitingRows, "released as not found")
    }

    /// The rows on screen are matched as the search matches them: without spaces or breaks, so rows wrapped at
    /// another width still count, and from the viewport's top.
    func testTheRowsOnScreenMatchWithoutSpacesFromTheTop() {
        let anchor = GhosttyKeptScrollAnchor(
            position: .rowsAboveBottom(10, cellOffset: 0), topRows: ["alpha beta gamma", "delta", "epsilon"]
        )
        XCTAssertTrue(GhosttyHeldAnchorPolicy.isShowing(anchor, in: ["alpha beta", "gamma delta", "epsilon", "zeta"]))
        XCTAssertFalse(GhosttyHeldAnchorPolicy.isShowing(anchor, in: ["zeta", "alpha beta gamma", "delta", "epsilon"]))
        XCTAssertFalse(GhosttyHeldAnchorPolicy.isShowing(anchor, in: ["alpha beta gamma", "delta"]))
        XCTAssertFalse(GhosttyHeldAnchorPolicy.isShowing(anchor, in: nil))
    }
}
