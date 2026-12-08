import XCTest
@testable import VoiceMux

/// The scroll soak's oracles find each way the picture can go wrong under the user, and nothing the user did.
final class GhosttyScrollFrameOracleTests: XCTestCase {
    private typealias Frame = GhosttyScrollFrame

    /// Frames 60 a second, from `start`, one per element of `lines`, in the history unless given.
    private func frames(
        _ lines: [Int?], start: Double = 10, region: Frame.Region = .history, blank: [Int]? = nil,
        touching: Bool = false
    ) -> [Frame] {
        lines.enumerated().map { index, line in
            Frame(
                time: start + Double(index) / 60, topLine: line, fromTop: Double(line ?? 0), region: region,
                blankRows: blank?[index] ?? 0, visibleRows: 44, touching: touching
            )
        }
    }

    private func run(_ frames: [Frame]) -> GhosttyScrollFrameOracle {
        var oracle = GhosttyScrollFrameOracle()
        for frame in frames { oracle.observe(frame) }
        oracle.finish()
        return oracle
    }

    func testAStillPictureInTheHistoryHasNothingToReport() {
        let oracle = run(frames(Array(repeating: 500, count: 120)))
        XCTAssertEqual(oracle.failureCount, 0, oracle.report)
        XCTAssertEqual(oracle.frameCount, 120)
    }

    func testAMoveInTheHistoryWithTheUserIdleIsUnsolicited() {
        let oracle = run(frames(Array(repeating: 500, count: 60) + Array(repeating: 503, count: 60)))
        XCTAssertEqual(oracle.counts[.unsolicited], 1, oracle.report)
        let violation = oracle.violations.first
        XCTAssertEqual(violation?.frame, 60)
        XCTAssertEqual(violation?.detail, "line 500 to line 503 (+3 lines)")
        // Six frames before it, it, and six after.
        XCTAssertEqual(violation?.window.count, 13, oracle.report)
        XCTAssertTrue(oracle.report.contains("! unsolicited frame=60"), oracle.report)
    }

    func testTheUsersOwnScrollMovesThePictureFreely() {
        let oracle = run(frames(Array(400..<480), touching: true))
        XCTAssertEqual(oracle.failureCount, 0, oracle.report)
    }

    func testTheTopLineGoingBackUnderOneDragIsJitter() {
        let lines: [Int?] = [500, 499, 498, 498, 499, 497, 496, 495]
        let oracle = run(frames(lines, touching: true))
        XCTAssertEqual(oracle.counts[.dragJitter], 1, oracle.report)
    }

    func testANewTouchMayGoTheOtherWay() {
        var drags = frames([500, 499, 498], touching: true) + frames([498], start: 11) + frames([499, 500, 501], start: 12, touching: true)
        drags[3].touching = false
        XCTAssertEqual(run(drags).counts[.dragJitter, default: 0], 0)
    }

    func testAMoveJustAfterTheScrollIsASettleNotAFailure() {
        var scroll = frames(Array(400..<430), touching: true)
        // Ten frames (167 ms) after the finger lifts, the place snaps two lines.
        let rest = frames(Array(repeating: 429, count: 10) + Array(repeating: 431, count: 30), start: scroll.last!.time + 1 / 60)
        scroll += rest
        let oracle = run(scroll)
        XCTAssertEqual(oracle.counts[.settle], 1, oracle.report)
        XCTAssertEqual(oracle.failureCount, 0, oracle.report)
    }

    func testAMoveInTheLiveGridIsDriftNotAFailure() {
        let oracle = run(frames(Array(repeating: 900, count: 40) + Array(repeating: 901, count: 40), region: .grid))
        XCTAssertEqual(oracle.counts[.gridDrift], 1, oracle.report)
        XCTAssertEqual(oracle.failureCount, 0, oracle.report)
    }

    func testOutputMovesThePictureAtTheBottom() {
        let oracle = run(frames(Array(900..<960), region: .bottom))
        XCTAssertEqual(oracle.failureCount, 0, oracle.report)
    }

    func testGoingToTheBottomWithTheUserIdleIsAJump() {
        let oracle = run(frames(Array(repeating: 500, count: 40)) + frames(Array(repeating: 958, count: 20), start: 11, region: .bottom))
        XCTAssertEqual(oracle.counts[.jumpToBottom], 1, oracle.report)
        XCTAssertEqual(oracle.counts[.unsolicited, default: 0], 0, "a jump is counted once: \(oracle.report)")
    }

    func testATopLineThatGoesAwayAndComesBackIsAFlicker() {
        let lines: [Int?] = Array(repeating: 500, count: 30) + [520, 520] + Array(repeating: 500, count: 30)
        let oracle = run(frames(lines))
        XCTAssertEqual(oracle.counts[.flicker], 1, oracle.report)
        XCTAssertTrue(
            oracle.violations.contains {
                $0.kind == .flicker && $0.detail == "top line moved 20.00 line(s) for 2 frame(s), back to +0.00 (history)"
            },
            oracle.report
        )
    }

    func testATopLineAwayForLongerIsNoFlicker() {
        let lines: [Int?] = Array(repeating: 500, count: 30) + Array(repeating: 520, count: 4) + Array(repeating: 500, count: 30)
        let oracle = run(frames(lines))
        XCTAssertEqual(oracle.counts[.flicker, default: 0], 0, oracle.report)
    }

    func testRowsBlankForAFrameAreAFlash() {
        var blank = Array(repeating: 0, count: 61)
        blank[30] = 12
        let oracle = run(frames(Array(repeating: 500, count: 61), blank: blank))
        XCTAssertEqual(oracle.counts[.blankFlash], 1, oracle.report)
    }

    func testRowsThatStayBlankAreNoFlash() {
        let blank = Array(repeating: 0, count: 30) + Array(repeating: 5, count: 31)
        let oracle = run(frames(Array(repeating: 500, count: 61), blank: blank))
        XCTAssertEqual(oracle.counts[.blankFlash, default: 0], 0, oracle.report)
    }

    /// A drag one row a frame past a blank history line shows it for a frame and moves it off: the rows moved, none
    /// blanked. Perf's seed-1 drag through Claude-like output.
    func testABlankLineScrollingPastIsNoFlash() {
        let lines = Array(500..<561)
        var blank = Array(repeating: 0, count: 61)
        blank[30] = 1
        let oracle = run(frames(lines, blank: blank, touching: true))
        XCTAssertEqual(oracle.counts[.blankFlash, default: 0], 0, oracle.report)
    }

    func testAReflowMayMoveThePicture() {
        var moved = frames(Array(repeating: 500, count: 30) + Array(repeating: 510, count: 30))
        moved[30].reflowing = true
        let oracle = run(moved)
        XCTAssertEqual(oracle.failureCount, 0, oracle.report)
    }

    func testWithoutLineNumbersTheRowsFromTheTopTellAMove() {
        var still = frames(Array(repeating: nil, count: 60))
        for index in still.indices { still[index].fromTop = index < 30 ? 120 : 140.5 }
        let oracle = run(still)
        XCTAssertEqual(oracle.counts[.unsolicited], 1, oracle.report)
        XCTAssertEqual(oracle.violations.first?.detail, "row 120.0 to row 140.5 (+20.5 rows)")
    }

    func testTheKeptViolationsStopAtTheLimitButTheCountsGoOn() {
        var lines: [Int?] = []
        for step in 0..<100 { lines += Array(repeating: 500 + step, count: 40) }
        let oracle = run(frames(lines))
        XCTAssertEqual(oracle.counts[.unsolicited], 99)
        XCTAssertEqual(oracle.violations.count, 60)
    }

    /// The user's recording (cut 17): at rest at the bottom, with Claude Code streaming above its live region, the
    /// content jumps down about two rows for a frame or two, then back.
    func testADipAtTheBottomWhileLinesStreamIsAFlicker() {
        var lines: [Int?] = (0..<120).map { 900 + $0 / 6 }
        lines[60] = 908
        lines[61] = 908
        let oracle = run(frames(lines, region: .bottom))
        XCTAssertEqual(oracle.counts[.flicker], 1, oracle.report)
        XCTAssertEqual(oracle.violations.first { $0.kind == .flicker }?.frame, 62, oracle.report)
    }

    func testLinesStreamingAtTheBottomAreNoFlicker() {
        let oracle = run(frames((0..<240).map { 900 + $0 / 2 }, region: .bottom))
        XCTAssertEqual(oracle.failureCount, 0, oracle.report)
    }

    func testThePictureMovingPartOfARowAndBackIsABounce() {
        var still = frames(Array(repeating: nil, count: 60), region: .bottom)
        for index in still.indices { still[index].fromTop = (30..<35).contains(index) ? 120.4 : 120 }
        let oracle = run(still)
        XCTAssertEqual(oracle.counts[.bounce], 1, oracle.report)
        XCTAssertEqual(oracle.counts[.flicker, default: 0], 0, "no line numbers, no line flicker")
    }

    func testABounceUnderTheFingerIsTheUsers() {
        var moving = frames(Array(repeating: nil, count: 60), region: .bottom, touching: true)
        for index in moving.indices { moving[index].fromTop = (30..<35).contains(index) ? 120.4 : 120 }
        XCTAssertEqual(run(moving).failureCount, 0)
    }

    func testGoingIntoTheHistoryWithTheUserIdleIsAJumpUp() {
        let oracle = run(frames(Array(repeating: 958, count: 30), region: .bottom) + frames(Array(repeating: 12, count: 30), start: 11))
        XCTAssertEqual(oracle.counts[.jumpUp], 1, oracle.report)
    }

    func testAnAlternateScreenOffTheTopForAWhileIsMislaidOnce() {
        var shown = frames(Array(repeating: nil, count: 80), region: .bottom)
        for index in shown.indices { shown[index].alternateTopRow = (10..<70).contains(index) ? 7 : 0 }
        let oracle = run(shown)
        XCTAssertEqual(oracle.counts[.altMislaid], 1, oracle.report)
        var brief = frames(Array(repeating: nil, count: 80), region: .bottom)
        for index in brief.indices { brief[index].alternateTopRow = index == 10 ? 7 : 0 }
        XCTAssertEqual(run(brief).counts[.altMislaid, default: 0], 0, "one frame before the first repaint is fine")
    }

    /// The travel and the slide drop for a full-screen program's screen in its first frame: a frame or two early, the
    /// screen before shows the tall grid's top rows under it (the htop entry flash).
    func testThePictureKeepsItsPlaceUntilTheProgramsFirstFrame() {
        func entry(droppedAt drop: Int) -> [Frame] {
            var shown = frames(Array(repeating: 900, count: 40), region: .bottom)
            for index in shown.indices {
                (shown[index].travel, shown[index].slide) = index < drop ? (318, 53) : (0, 0)
                if index >= 20 { shown[index].alternateTopRow = 0 }
            }
            return shown
        }
        let early = run(entry(droppedAt: 18))
        XCTAssertEqual(early.counts[.altEntry], 1, early.report)
        XCTAssertEqual(early.violations.first?.frame, 18)
        XCTAssertEqual(run(entry(droppedAt: 20)).counts[.altEntry, default: 0], 0, "dropped with the first frame")
        XCTAssertEqual(run(entry(droppedAt: 10)).counts[.altEntry, default: 0], 0, "long before the program")
        var typed = entry(droppedAt: 19)
        typed[19].userMoving = true
        XCTAssertEqual(run(typed).counts[.altEntry, default: 0], 0, "the user moved it")
    }

    func testAfterTheProgramLeavesThePictureIsAtTheBottomAtOnce() {
        var left = frames(Array(repeating: nil, count: 40), region: .bottom)
        for index in 0..<20 { left[index].alternateTopRow = 0 }
        for index in 20..<26 { left[index].region = .grid }
        let oracle = run(left)
        XCTAssertEqual(oracle.counts[.altExit], 1, oracle.report)
        var clean = frames(Array(repeating: nil, count: 40), region: .bottom)
        for index in 0..<20 { clean[index].alternateTopRow = 0 }
        XCTAssertEqual(run(clean).counts[.altExit, default: 0], 0)
    }

    /// A stall with no frames doesn't use up the user's span: the keyboard tap's move that lands after it is theirs.
    func testAStallOfTheMainThreadDoesNotUseUpTheUsersSpan() {
        XCTAssertEqual(GhosttyScrollFrameProbe.startPastStall(10.0, span: 0.8, from: 10.5, to: 11.5), 11.0)
        XCTAssertEqual(GhosttyScrollFrameProbe.startPastStall(10.0, span: 0.8, from: 10.5, to: 10.52), 10.0)
        XCTAssertEqual(GhosttyScrollFrameProbe.startPastStall(10.0, span: 0.8, from: 11.0, to: 12.0), 10.0)
    }

    /// Ghostty's viewport text leaves out blank rows at the end, so a history line that is blank on the bottom row
    /// counts as one fewer row, not a blank one; the probe counts every row of the viewport, as the screen shows them.
    func testABlankLineOnTheBottomRowIsStillAVisibleBlankRow() {
        let pane = GhosttyPaneScrollContainerView.self
        XCTAssertEqual(pane.viewportRows(["line 1", "", "line 3"], count: 3), ["line 1", "", "line 3"])
        XCTAssertEqual(pane.viewportRows(["line 1", "line 2"], count: 4), ["line 1", "line 2", "", ""])
        XCTAssertEqual(pane.viewportRows(["line 1", "line 2"], count: 1), ["line 1", "line 2"])
    }

    /// At rest the picture's top sits on a row's edge, and the point math puts it a hair above or below it from one
    /// frame to the next. A row showing less than a sliver isn't the picture's top line, nor its last row: reading it
    /// as one counted a line's move that the screen never made (soak seed 3, 2026-12-08, top/cell 50.000).
    func testARowShowingOnlyAHairIsNotOnThePicture() {
        let pane = GhosttyPaneScrollContainerView.self
        let cell: CGFloat = 52.5
        for noise: CGFloat in [-0.0001, 0, 0.0001] {
            XCTAssertEqual(pane.visibleRows(top: 50 * cell + noise, bottom: 83 * cell + noise, cell: cell, count: 100), 50...82,
                           "noise \(noise)")
        }
        XCTAssertEqual(pane.visibleRows(top: 50.5 * cell, bottom: 82.5 * cell, cell: cell, count: 100), 50...82)
        XCTAssertEqual(pane.visibleRows(top: 49.9 * cell, bottom: 83.1 * cell, cell: cell, count: 100), 49...83)
        XCTAssertEqual(pane.visibleRows(top: -3 * cell, bottom: 120 * cell, cell: cell, count: 100), 0...99)
        XCTAssertEqual(pane.visibleRows(top: 99.5 * cell, bottom: 99.5 * cell, cell: cell, count: 100), 99...99)
    }

    /// The probe reads the rows of the frame on screen, not the terminal's newer ones: they're read once, at the first
    /// read after the renderer publishes the frame, and kept until the next one, however the terminal moves on.
    @MainActor
    func testTheProbeKeepsTheRowsOfTheFrameOnScreen() {
        var terminal = ["line 1", "line 2"]
        var reads = 0
        let read: (GhosttySurfaceScrollState?) -> [String]? = { _ in
            reads += 1
            return terminal
        }
        var shown = GhosttyPublishedFrameRows<[String]>()
        shown.framePublished()
        XCTAssertEqual(reads, 0, "rows were read while the frame was published, under the renderer's draw")
        XCTAssertEqual(shown.rows(read: read), ["line 1", "line 2"])
        terminal = ["line 2", "line 3"]
        XCTAssertEqual(shown.rows(read: read), ["line 1", "line 2"], "the terminal's rows, before a frame drew them")
        XCTAssertEqual(reads, 1)
        shown.framePublished()
        XCTAssertEqual(shown.rows(read: read), ["line 2", "line 3"])
        XCTAssertEqual(shown.rows(read: read), ["line 2", "line 3"])
        XCTAssertEqual(reads, 2)
    }

    /// A kit that sends each frame's scroll state says which rows the frame drew: the read is given the frame's own,
    /// never an older frame's.
    func testTheProbeReadsTheRowsTheFrameWasDrawnAt() {
        var shown = GhosttyPublishedFrameRows<[String]>()
        let drawn = GhosttySurfaceScrollState(total: 700, offset: 617, len: 83, cellOffset: 0)
        shown.framePublished(scroll: drawn)
        var given: GhosttySurfaceScrollState?
        XCTAssertEqual(shown.rows { given = $0; return ["line 618"] }, ["line 618"])
        XCTAssertEqual(given, drawn)
        shown.framePublished()
        _ = shown.rows { given = $0; return [] }
        XCTAssertNil(given, "a frame with no scroll state of its own was read at an older frame's")
    }

    /// Rows read by number are the frame's only while no row went off the history's top. A full scrollback drops a
    /// whole page as a line arrives, so the total falls although rows keep coming; a clear drops it all. Either way
    /// the frame's rows are unknown, and the probe skips the frame rather than guess.
    func testRowsDroppedOffTheHistorysTopLeaveAFramesRowsUnknown() {
        let frame = GhosttySurfaceScrollState(total: 5600, offset: 5517, len: 83, cellOffset: 0)
        func keep(_ total: UInt64) -> Bool {
            GhosttyPublishedFrameRows<[String]>.rowsKeepTheirNumbers(
                drawnAt: frame, now: GhosttySurfaceScrollState(total: total, offset: total - 83, len: 83, cellOffset: 0)
            )
        }
        XCTAssertTrue(keep(5600), "nothing since the frame")
        XCTAssertTrue(keep(5603), "rows pushed into a history with room: the frame's keep their numbers")
        XCTAssertFalse(keep(5600 - 312 + 2), "a full scrollback dropped a page as lines came")
        XCTAssertFalse(keep(83), "a clear")
    }
}
