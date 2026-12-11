import XCTest

@testable import VoiceMux

/// The pane's document with the tall screen (`TmuxClientSizePolicy`): tmux's grid is taller than the screen, so the
/// scroll view shows only the top of the pane's surface (its window). The document is the history, then the grid's
/// used rows, then the window's part below the toolbar: scrolling moves the surface within the grid region first,
/// and past the grid's top row moves Ghostty's viewport into the history, as before.
///
/// The numbers are a phone's: 53 px rows at 3x, a window of 3 top overscan rows, 33 shown rows and 2 rows under the
/// toolbar, and a grid of 83 rows (2.5 x 33).
final class GhosttyPaneTallGridTests: XCTestCase {
    private let cell: CGFloat = 53.0 / 3
    private let topRows: CGFloat = 3
    private let shownRows: CGFloat = 33
    private let bottomRows: CGFloat = 2
    private let tallRows: CGFloat = 83

    /// The scroll view's height: the part of the pane above the screen's bottom edge.
    private var window: CGFloat { (topRows + shownRows + bottomRows) * cell }
    /// The surface's height: tmux's tall grid and the overscan rows.
    private var surface: CGFloat { (topRows + tallRows + bottomRows) * cell }
    /// From the pane's top to the toolbar's top: the toolbar covers part of the window's last rows.
    private var followTarget: CGFloat { window - 1.6 * cell }
    private var len: UInt64 { UInt64(topRows + tallRows + bottomRows) }

    private func state(history: UInt64, offset: UInt64? = nil) -> GhosttySurfaceScrollState {
        GhosttySurfaceScrollState(total: len + history, offset: offset ?? history, len: len, cellOffset: 0)
    }

    /// The frame's rows with `lines` printed and the cursor on the row under them, in points from the pane's top.
    private func rows(lines: CGFloat) -> GhosttyFrameRows {
        let cursorTop = (topRows + lines) * cell
        return GhosttyFrameRows(cursorTop: cursorTop, cursorBottom: cursorTop + cell, contentBottom: cursorTop)
    }

    private func travel(_ rows: GhosttyFrameRows?) -> CGFloat {
        GhosttyPaneScrollGeometry.gridTravel(
            rows: rows, followTarget: followTarget, windowHeight: window, surfaceHeight: surface, cellHeight: cell
        )
    }

    private func document(history: UInt64, travel: CGFloat) -> CGFloat {
        GhosttyPaneScrollGeometry.documentHeight(
            viewportHeight: window, cellHeight: cell, state: state(history: history), gridTravel: travel
        )
    }

    // MARK: The window

    /// A pane taller than the screen scrolls in the part above the screen's bottom edge; a pane that ends at it
    /// (today's, or the tall screen at a factor of 1) scrolls in all of itself, a float's error past it or not.
    func testTheScrollWindowIsThePartAboveTheScreensBottomEdge() {
        XCTAssertEqual(
            GhosttyPaneScrollGeometry.scrollWindowHeight(paneHeight: surface, screenBottom: window, cellHeight: cell),
            window
        )
        for pane in [window, window + 0.000_1, window - 0.000_1, window + cell / 3] {
            XCTAssertEqual(
                GhosttyPaneScrollGeometry.scrollWindowHeight(paneHeight: pane, screenBottom: window, cellHeight: cell),
                pane
            )
        }
        XCTAssertEqual(
            GhosttyPaneScrollGeometry.scrollWindowHeight(paneHeight: surface, screenBottom: 0, cellHeight: cell),
            surface, "a screen's bottom above the pane's first row isn't a window"
        )
        XCTAssertEqual(
            GhosttyPaneScrollGeometry.scrollWindowHeight(paneHeight: surface, screenBottom: window, cellHeight: 0),
            surface
        )
    }

    // MARK: Panel C: nothing yet

    /// A prompt on the grid's first row: nothing travels, the document is the window, and the surface's first row
    /// is at the window's top, under the breadcrumbs. The scroll view can't scroll.
    func testAnEmptyPaneIsTopAlignedAndCantScroll() {
        let travel = travel(rows(lines: 0))
        XCTAssertEqual(travel, 0)
        let height = document(history: 0, travel: travel)
        XCTAssertEqual(height, window, accuracy: 0.000_1)
        let maxOffset = max(0, height - window)
        XCTAssertEqual(maxOffset, 0, accuracy: 0.000_1)
        XCTAssertEqual(
            GhosttyPaneScrollGeometry.contentOffsetY(
                for: state(history: 0), cellHeight: cell, maxContentOffsetY: maxOffset, gridTravel: travel
            ),
            0
        )
        XCTAssertEqual(
            GhosttyPaneScrollGeometry.surfaceOrigin(forContentOffsetY: 0, maxContentOffsetY: maxOffset, gridTravel: 0),
            0
        )
    }

    /// Nothing drawn, or no frame yet: nothing travels.
    func testNothingDrawnTravelsNothing() {
        XCTAssertEqual(travel(nil), 0)
        XCTAssertEqual(travel(GhosttyFrameRows(cursorTop: nil, cursorBottom: nil, contentBottom: nil)), 0)
    }

    // MARK: Panel D: filling up

    /// 60 lines and the cursor under them on a 33-row window: the surface travels up whole rows until the cursor's
    /// row ends above the toolbar, and at the bottom the offset follows it there. The lines above the phone's top
    /// are the grid region's: scrolling up through them moves the surface, not Ghostty's viewport.
    func testOutputFollowsTheCursorAboveTheToolbar() throws {
        let rows = rows(lines: 60)
        let travel = travel(rows)
        XCTAssertEqual(travel / cell, 28, accuracy: 0.000_1, "61 used rows less 33 shown, a part row under the toolbar")
        let height = document(history: 0, travel: travel)
        XCTAssertEqual(height, window + travel, accuracy: 0.000_1)
        let maxOffset = height - window
        let followed = GhosttyPaneScrollGeometry.contentOffsetY(
            for: state(history: 0), cellHeight: cell, maxContentOffsetY: maxOffset, gridTravel: travel
        )
        XCTAssertEqual(followed, maxOffset, "at the bottom the offset follows the cursor")
        let origin = GhosttyPaneScrollGeometry.surfaceOrigin(
            forContentOffsetY: followed, maxContentOffsetY: maxOffset, gridTravel: travel
        )
        XCTAssertEqual(origin, 0, accuracy: 0.000_1, "the surface's row 0 stays at the document's grid top")
        let cursorBottomOnScreen = try XCTUnwrap(rows.cursorBottom) + origin - followed
        XCTAssertLessThanOrEqual(cursorBottomOnScreen, followTarget + 0.000_1, "the cursor's row ends under the toolbar")
        XCTAssertGreaterThan(cursorBottomOnScreen, followTarget - cell, "the cursor's row isn't the last above it")

        // Up the grid region: Ghostty's viewport stays on its active area, the surface moves down the window.
        for rowsUp in 0...28 {
            let offsetY = maxOffset - CGFloat(rowsUp) * cell
            XCTAssertEqual(
                GhosttyPaneScrollGeometry.position(
                    forContentOffsetY: offsetY, cellHeight: cell, state: state(history: 0), maxContentOffsetY: maxOffset,
                    gridTravel: travel
                ),
                GhosttyPaneScrollPosition(row: 0, cellOffset: 0)
            )
            let surfaceTop = GhosttyPaneScrollGeometry.surfaceOrigin(
                forContentOffsetY: offsetY, maxContentOffsetY: maxOffset, gridTravel: travel
            ) - offsetY
            XCTAssertEqual(surfaceTop, -CGFloat(28 - rowsUp) * cell, accuracy: 0.000_1)
        }
    }

    /// The surface never travels so far that its last row ends above the window's: a grid filled to its last row
    /// travels its rows less the window's.
    func testTheTravelStopsAtTheSurfacesLastRow() {
        XCTAssertEqual(travel(rows(lines: 82)) / cell, 50, accuracy: 0.000_1)
        XCTAssertEqual(travel(rows(lines: 200)) / cell, 50, accuracy: 0.000_1)
    }

    /// With the keyboard, the composer or the agent's bar up, the slide is on top of the travel: its rows are the
    /// frame's, raised by the travel, and its lift adds to it.
    func testTheCoverSlidesOnTopOfTheTravel() throws {
        let rows = rows(lines: 60)
        let travel = travel(rows)
        let raised = GhosttyPaneScrollGeometry.rowsInWindow(rows, gridTranslate: travel)
        XCTAssertEqual(try XCTUnwrap(raised.cursorBottom), try XCTUnwrap(rows.cursorBottom) - travel, accuracy: 0.000_1)
        XCTAssertEqual(try XCTUnwrap(raised.contentBottom), try XCTUnwrap(rows.contentBottom) - travel, accuracy: 0.000_1)
        XCTAssertEqual(try XCTUnwrap(raised.cursorTop), try XCTUnwrap(rows.cursorTop) - travel, accuracy: 0.000_1)
        let cover = 10 * cell
        let slide = GhosttyPaneScrollGeometry.slide(
            contentBottom: raised.contentBottom, cursorBottom: raised.cursorBottom, cover: cover,
            visibleHeight: followTarget, cellHeight: cell
        )
        XCTAssertEqual(slide / cell, 10, accuracy: 0.000_1, "the slide is at most the cover's rows")

        let maxOffset = document(history: 0, travel: travel) - window
        let offsetY = maxOffset + slide
        let lift = GhosttyPaneScrollGeometry.surfaceLift(contentOffsetY: offsetY, maxContentOffsetY: maxOffset, slide: slide)
        let origin = GhosttyPaneScrollGeometry.surfaceOrigin(
            forContentOffsetY: offsetY, maxContentOffsetY: maxOffset, gridTravel: travel
        )
        XCTAssertEqual(origin - lift - offsetY, -(travel + slide), accuracy: 0.000_1)
        let cursorBottomOnScreen = try XCTUnwrap(rows.cursorBottom) + origin - lift - offsetY
        XCTAssertLessThanOrEqual(cursorBottomOnScreen, followTarget - cover + 0.000_1, "the cursor's row ends under the cover")
        XCTAssertEqual(
            GhosttyPaneScrollGeometry.position(
                forContentOffsetY: offsetY, cellHeight: cell, state: state(history: 0), maxContentOffsetY: maxOffset,
                gridTravel: travel
            ),
            GhosttyPaneScrollPosition(row: 0, cellOffset: 0)
        )
    }

    // MARK: Panel B: full

    /// 200 lines on the 83-row grid: 118 rows of history above the full grid. The history comes first in the
    /// document, then the grid region, which the surface travels its 50 rows through.
    func testAFullGridHasItsHistoryAboveTheGridRegion() {
        let history: UInt64 = 118
        let travel = travel(rows(lines: 82))
        let height = document(history: history, travel: travel)
        XCTAssertEqual(height, CGFloat(history) * cell + window + travel, accuracy: 0.000_1)
        let maxOffset = height - window
        XCTAssertEqual(
            GhosttyPaneScrollGeometry.contentOffsetY(
                for: state(history: history), cellHeight: cell, maxContentOffsetY: maxOffset, gridTravel: travel
            ),
            maxOffset
        )
        let row = GhosttyPaneScrollGeometry.contentOffsetY(
            for: state(history: history, offset: 100), cellHeight: cell, maxContentOffsetY: maxOffset, gridTravel: travel
        )
        XCTAssertEqual(row, 100 * cell, accuracy: 0.000_1, "a row of the history is where it was")
    }

    /// Across the grid's top row the picture moves a row for every row scrolled: the row at the window's top is
    /// the offset's row, whether the surface moved (in the grid region) or Ghostty's viewport did (in the history).
    func testTheSeamIsContinuous() {
        let history: UInt64 = 118
        let travel = travel(rows(lines: 82))
        let maxOffset = document(history: history, travel: travel) - window
        let seam = maxOffset - travel
        XCTAssertEqual(seam, CGFloat(history) * cell, accuracy: 0.000_1)
        var row = maxOffset / cell
        for step in 0...80 {
            let offsetY = maxOffset - CGFloat(step) * cell
            guard let position = GhosttyPaneScrollGeometry.position(
                forContentOffsetY: offsetY, cellHeight: cell, state: state(history: history), maxContentOffsetY: maxOffset,
                gridTravel: travel
            ) else { return XCTFail("no position at \(offsetY)") }
            let origin = GhosttyPaneScrollGeometry.surfaceOrigin(
                forContentOffsetY: offsetY, maxContentOffsetY: maxOffset, gridTravel: travel
            )
            // The row at the window's top: Ghostty's viewport's row, and the rows the surface moved up past it.
            let topRow = CGFloat(position.row) + CGFloat(position.cellOffset) + (offsetY - origin) / cell
            XCTAssertEqual(topRow, row, accuracy: 0.000_1, "step \(step): \(position), origin \(origin)")
            if offsetY >= seam - 0.000_1 {
                XCTAssertEqual(position.row, history, "step \(step): the grid region moved Ghostty's viewport")
            } else {
                XCTAssertEqual(origin, offsetY, accuracy: 0.000_1, "step \(step): the surface isn't on the window")
                XCTAssertLessThan(position.row, history, "step \(step)")
            }
            row -= 1
        }
        // Part way up a row of history, as during a drag.
        let between = GhosttyPaneScrollGeometry.position(
            forContentOffsetY: seam - cell / 4, cellHeight: cell, state: state(history: history),
            maxContentOffsetY: maxOffset, gridTravel: travel
        )
        XCTAssertEqual(between?.row, history - 1)
        XCTAssertEqual(between?.cellOffset ?? 0, 0.75, accuracy: 0.000_1)
    }

    // MARK: Resting and scrolling to the bottom

    /// A scroll rests on whole rows in the grid region too, so a row boundary still meets the screen's bottom edge,
    /// and within half a row of the followed bottom it rests there.
    func testARestInTheGridRegionIsOnAWholeRow() {
        let travel = travel(rows(lines: 60))
        let maxOffset = document(history: 40, travel: travel) - window
        let seam = maxOffset - travel
        XCTAssertEqual(
            GhosttyPaneScrollGeometry.restingContentOffsetY(
                target: seam + 5.3 * cell, cellHeight: cell, maxContentOffsetY: maxOffset
            ),
            seam + 5 * cell, accuracy: 0.000_1
        )
        XCTAssertEqual(
            GhosttyPaneScrollGeometry.restingContentOffsetY(
                target: maxOffset - 0.4 * cell, cellHeight: cell, maxContentOffsetY: maxOffset
            ),
            maxOffset
        )
        XCTAssertTrue(
            GhosttyPaneScrollGeometry.isAtBottom(
                contentOffsetY: maxOffset - 0.4 * cell, cellHeight: cell, maxContentOffsetY: maxOffset
            )
        )
        XCTAssertFalse(
            GhosttyPaneScrollGeometry.isAtBottom(contentOffsetY: seam, cellHeight: cell, maxContentOffsetY: maxOffset),
            "the grid's top row isn't the bottom: the followed bottom is"
        )
    }

    /// A rest in the grid region stays where it is while Ghostty is at its bottom; scrolling to the bottom is the
    /// followed bottom, not the grid's last row.
    func testARestInTheGridRegionAndTheScrollToBottom() {
        let travel = travel(rows(lines: 60))
        let maxOffset = document(history: 40, travel: travel) - window
        let seam = maxOffset - travel
        XCTAssertEqual(
            GhosttyPaneScrollGeometry.contentOffsetY(
                for: state(history: 40), cellHeight: cell, maxContentOffsetY: maxOffset, gridTravel: travel,
                gridRest: 5 * cell
            ),
            seam + 5 * cell, accuracy: 0.000_1
        )
        XCTAssertEqual(
            GhosttyPaneScrollGeometry.contentOffsetY(
                for: state(history: 40), cellHeight: cell, maxContentOffsetY: maxOffset, gridTravel: travel,
                gridRest: 500 * cell
            ),
            maxOffset, "a rest past the travel is the followed bottom"
        )
        var grid = GhosttyPaneGridScroll()
        grid.take(targetRows: 28)
        grid.rest(atRows: 5, targetRows: 28)
        XCTAssertEqual(grid.restRows, 5)
        XCTAssertEqual(grid.rowsAboveFollowedBottom, 23)
        XCTAssertTrue(grid.follow())
        XCTAssertNil(grid.restRows)
        XCTAssertEqual(grid.rowsAboveFollowedBottom, 0)
        XCTAssertEqual(grid.travelRows, 28)
        XCTAssertFalse(grid.follow(), "following already")
    }

    // MARK: Hysteresis

    /// At the bottom the document never shrinks: Ink's footer erase lowers the used rows for a frame. A clear, an
    /// alternate screen, a resize, or the user's scroll coming to rest in the grid region lets the frame's rows set
    /// it again; a release at the followed bottom only grows it.
    func testTheTravelNeverShrinksAtTheBottomUntilAResetOrARest() {
        var grid = GhosttyPaneGridScroll()
        XCTAssertTrue(grid.take(targetRows: 28))
        XCTAssertFalse(grid.take(targetRows: 26), "a frame that draws less for a moment")
        XCTAssertEqual(grid.travelRows, 28)
        XCTAssertTrue(grid.take(targetRows: 30))
        XCTAssertEqual(grid.travelRows, 30)

        XCTAssertTrue(grid.reset())
        XCTAssertEqual(grid.travelRows, 30, "a reset waits for the next frame's rows")
        XCTAssertTrue(grid.take(targetRows: 0))
        XCTAssertEqual(grid.travelRows, 0, "the clear's frame sets the travel")
        XCTAssertTrue(grid.take(targetRows: 4))
        XCTAssertFalse(grid.take(targetRows: 2))
        XCTAssertEqual(grid.travelRows, 4)

        // The user's rest in the grid region recomputes it from the frame on screen.
        grid.take(targetRows: 12)
        grid.rest(atRows: 2, targetRows: 9)
        XCTAssertEqual(grid.travelRows, 9)
        XCTAssertEqual(grid.restRows, 2)
        // Let go at the followed bottom during Ink's footer dip: the frame on screen draws less for a moment, and the
        // followed bottom doesn't come up with it.
        grid.take(targetRows: 12)
        grid.rest(atRows: nil, targetRows: 10)
        XCTAssertEqual(grid.travelRows, 12, "a release at the followed bottom shrank the travel")
        XCTAssertNil(grid.restRows)
        grid.rest(atRows: nil, targetRows: 14)
        XCTAssertEqual(grid.travelRows, 14)
        // A rest in the history can't read the active area's rows: the next frame at the bottom sets it.
        grid.rest(atRows: nil, targetRows: nil)
        XCTAssertEqual(grid.travelRows, 14)
        XCTAssertTrue(grid.take(targetRows: 3))
        XCTAssertEqual(grid.travelRows, 3)
        // After a reset, a release at the followed bottom takes the frame's travel, smaller or not.
        grid.take(targetRows: 12)
        grid.reset()
        grid.rest(atRows: nil, targetRows: 5)
        XCTAssertEqual(grid.travelRows, 5)
    }

    /// A screen erased with no clear the scanner counts (bash's `clear` inside tmux is `ESC[H ESC[J`, a home and an
    /// erase below) leaves the cursor on the grid's top row. A travel that only grew would keep the window on the
    /// rows under it, blank, with the prompt above the phone's top (cut 19, live-a). A frame whose used rows all end
    /// above the window's top takes its own travel at once; Ink's footer dip, which still draws in the window, doesn't.
    func testAFrameThatDrawsNothingInTheWindowTakesItsTravel() {
        var grid = GhosttyPaneGridScroll()
        grid.take(targetRows: 49, usedRows: 82)
        XCTAssertFalse(grid.take(targetRows: 46, usedRows: 79), "Ink's footer dip still draws in the window")
        XCTAssertEqual(grid.travelRows, 49)
        XCTAssertFalse(grid.take(targetRows: 0, usedRows: 50), "the window's top row is still drawn")
        XCTAssertEqual(grid.travelRows, 49)
        XCTAssertTrue(grid.take(targetRows: 0, usedRows: 1), "the erased screen's prompt on the grid's top row")
        XCTAssertEqual(grid.travelRows, 0)
        grid.take(targetRows: 0, usedRows: 19)
        XCTAssertEqual(grid.travelRows, 0, "the rows after it fit the window")

        // The window's rows are the user's while they rest in the grid region: their rest keeps the travel.
        grid.take(targetRows: 49, usedRows: 82)
        grid.rest(atRows: 30, targetRows: 49)
        XCTAssertFalse(grid.take(targetRows: 0, usedRows: 1))
        XCTAssertEqual(grid.travelRows, 49)
        XCTAssertEqual(grid.restRows, 30)
    }

    func testTheUsedRowsAreTheContentsAndTheCursorsWholeRows() {
        let rows = GhosttyFrameRows(cursorTop: 0, cursorBottom: cell, contentBottom: cell * 0.5)
        XCTAssertEqual(GhosttyPaneScrollGeometry.usedRows(rows, cellHeight: cell), 1)
        let tall = GhosttyFrameRows(cursorTop: cell * 3, cursorBottom: cell * 4, contentBottom: cell * 18.0005)
        XCTAssertEqual(GhosttyPaneScrollGeometry.usedRows(tall, cellHeight: cell), 18, "a float's error isn't a row")
        XCTAssertNil(GhosttyPaneScrollGeometry.usedRows(nil, cellHeight: cell))
        XCTAssertNil(GhosttyPaneScrollGeometry.usedRows(rows, cellHeight: 0))
    }

    /// A full-screen program is shown from its top only once a frame of its screen is on screen: Ghostty's route says
    /// alternate screen a frame before the renderer draws it, and the tall grid's frame still on screen keeps its
    /// travel and slide until then, or its top rows show. The alternate screen keeps no history, so a frame drawn on it
    /// has a scroll total of its rows. A frame with no scroll state (an older kit) or no frame yet goes by the route.
    func testAFullScreenProgramIsShownFromItsTopOnceAFrameOfItsScreenIsOnScreen() {
        func shows(_ isOnAlternateScreen: Bool, _ scroll: GhosttySurfaceScrollState?, frame: Bool = true) -> Bool {
            var rows = rows(lines: 40)
            rows.scroll = scroll
            return GhosttyPaneScrollGeometry.showsAlternateScreen(
                isOnAlternateScreen: isOnAlternateScreen, frame: frame ? rows : nil
            )
        }
        let primary = state(history: 617)
        let alternate = state(history: 0)
        XCTAssertFalse(shows(true, primary), "the tall grid's frame is still on screen")
        XCTAssertTrue(shows(true, alternate))
        XCTAssertFalse(shows(true, state(history: 617, offset: 300)), "a frame scrolled into the history")
        XCTAssertTrue(shows(true, nil), "an older kit's frame has no scroll state")
        XCTAssertTrue(shows(true, nil, frame: false), "no frame yet")
        XCTAssertFalse(shows(false, alternate), "a pane with no history isn't a full-screen program")
        XCTAssertFalse(shows(false, primary))
    }

    /// Back at today's size (a factor of 1): nothing travels or rests, whatever the travel was.
    func testLeavingTheTallScreenStopsTheTravel() {
        var grid = GhosttyPaneGridScroll()
        grid.take(targetRows: 12)
        grid.rest(atRows: 4, targetRows: 12)
        XCTAssertTrue(grid.stopTraveling())
        XCTAssertEqual(grid.travelRows, 0)
        XCTAssertNil(grid.restRows)
        XCTAssertFalse(grid.awaitsRows)
        XCTAssertFalse(grid.stopTraveling())
    }

    /// A frame under a held redraw frame that asks for a travel (the resize back to the tall rows as a program leaves
    /// its alternate screen) is refused while the hold lasts; the hold's end reports it, so the frame on screen's
    /// travel is taken then, as a shell gone quiet draws no frame after it. A hold no frame asked under moves nothing.
    func testATravelAskedForUnderAHoldIsTakenAtItsEnd() {
        var grid = GhosttyPaneGridScroll()
        grid.take(targetRows: 50)
        grid.stopTraveling()
        grid.reset()
        grid.freeze()
        XCTAssertFalse(grid.take(targetRows: 50), "a frame under the hold set the travel")
        XCTAssertEqual(grid.travelRows, 0)
        XCTAssertTrue(grid.thaw(), "the hold's end didn't report the travel a frame asked for")
        XCTAssertTrue(grid.take(targetRows: 50))
        XCTAssertEqual(grid.travelRows, 50)

        grid.freeze()
        XCTAssertFalse(grid.thaw(), "a hold no frame asked under reported a change")
        grid.freeze()
        grid.take(targetRows: 50)
        XCTAssertTrue(grid.thaw(), "the hold's end didn't report a frame's ask")
        grid.freeze()
        XCTAssertFalse(grid.thaw(), "an ask was reported again at the next hold's end")
    }

    /// A frame under a held redraw frame that would move the slide (a shell back from its alternate screen, its
    /// cursor deep in a tall grid yet to travel) leaves the held picture where it is; the hold's end reports it, so
    /// the frame on screen's rows are taken then, with the travel. Outside a hold there is nothing to remember.
    func testASlideAskedForUnderAHoldIsTakenAtItsEnd() {
        var grid = GhosttyPaneGridScroll()
        grid.refuseSlide()
        grid.freeze()
        XCTAssertFalse(grid.thaw(), "a slide asked for outside the hold was reported at its end")
        grid.freeze()
        grid.refuseSlide()
        XCTAssertTrue(grid.thaw(), "the hold's end didn't report the slide a frame asked for")
        grid.freeze()
        XCTAssertFalse(grid.thaw(), "a slide was reported again at the next hold's end")
    }

    /// The user's scroll resting in the slide's room, with the tall screen or without: it stays until the bottom is
    /// followed again (the scroll to bottom button, input) or a reset, and a rest in the grid takes its place. Under a
    /// held redraw frame a reset drops it at the hold's end, as it does a rest in the grid.
    func testARestInTheSlideStaysUntilTheBottomIsFollowed() {
        var grid = GhosttyPaneGridScroll()
        XCTAssertTrue(grid.restInSlide(rows: 2))
        XCTAssertEqual(grid.slideRestRows, 2)
        XCTAssertEqual(grid.rowsAboveFollowedBottom, 0, "a slide's rows are no rows of the terminal's")
        XCTAssertFalse(grid.restInSlide(rows: 2))
        XCTAssertFalse(grid.take(targetRows: 0), "a frame at the bottom moved the rest in the slide")
        XCTAssertFalse(grid.historyGrew(byRows: 3))
        XCTAssertEqual(grid.slideRestRows, 2)
        XCTAssertTrue(grid.follow())
        XCTAssertNil(grid.slideRestRows)
        XCTAssertFalse(grid.follow())

        XCTAssertTrue(grid.restInSlide(rows: 0) == false && grid.slideRestRows == nil, "no rows up is the slid bottom")
        grid.restInSlide(rows: 3)
        XCTAssertTrue(grid.reset())
        XCTAssertNil(grid.slideRestRows)

        var tall = GhosttyPaneGridScroll()
        tall.take(targetRows: 20)
        tall.restInSlide(rows: 4)
        tall.rest(atRows: 12, targetRows: 20)
        XCTAssertNil(tall.slideRestRows, "a rest in the grid kept the one in the slide")
        tall.restInSlide(rows: 4)
        tall.userRest(atRows: nil, targetRows: 20)
        XCTAssertEqual(tall.slideRestRows, 4, "a rest at the grid's bottom dropped the one in the slide")
        XCTAssertTrue(tall.stopTraveling())
        XCTAssertNil(tall.slideRestRows)

        var held = GhosttyPaneGridScroll()
        held.restInSlide(rows: 2)
        held.freeze()
        held.reset()
        XCTAssertEqual(held.slideRestRows, 2, "a reset moved the held picture's place")
        XCTAssertTrue(held.thaw())
        XCTAssertNil(held.slideRestRows, "the reset under the hold didn't follow the bottom at its end")
    }

    /// A reset follows the bottom again, and a rest past a shrunk travel is at its end.
    func testAResetFollowsAndARestStaysWithinTheTravel() {
        var grid = GhosttyPaneGridScroll()
        grid.take(targetRows: 20)
        grid.rest(atRows: 15, targetRows: 20)
        XCTAssertEqual(grid.restRows, 15)
        grid.rest(atRows: 15, targetRows: 10)
        XCTAssertNil(grid.restRows, "a rest at the end of the travel is the followed bottom")
        grid.rest(atRows: 4, targetRows: 10)
        XCTAssertTrue(grid.reset())
        XCTAssertNil(grid.restRows)
    }

    /// Rows pushed into the history while the user rests in the grid region: the rows they read moved up that many
    /// rows of the grid, and the rest goes with them. Past the grid's top row the place goes on up into the history
    /// (`rowsPastTop`), for Ghostty's viewport to go up by, rather than following the output from there.
    func testARestInTheGridGoesUpWithRowsPushedIntoTheHistory() {
        var grid = GhosttyPaneGridScroll()
        grid.take(targetRows: 50)
        grid.rest(atRows: 10, targetRows: 50)
        XCTAssertTrue(grid.historyGrew(byRows: 3))
        XCTAssertEqual(grid.restRows, 7)
        XCTAssertEqual(grid.takeRowsPastTop(), 0)
        XCTAssertTrue(grid.historyGrew(byRows: 30))
        XCTAssertNil(grid.restRows, "the place is in the history now")
        XCTAssertEqual(grid.takeRowsPastTop(), 23, "the rows past the grid's top were lost")
        XCTAssertEqual(grid.takeRowsPastTop(), 0, "taken once")
        XCTAssertFalse(grid.historyGrew(byRows: 3), "Ghostty's viewport keeps the place in the history")

        grid.rest(atRows: 0, targetRows: 50)
        XCTAssertTrue(grid.historyGrew(byRows: 4), "a rest at the grid's top row goes on up")
        XCTAssertEqual(grid.takeRowsPastTop(), 4)
        grid.follow()
        XCTAssertFalse(grid.historyGrew(byRows: 3), "following, the rest is the bottom")
    }

    /// A rest far below the grid's top pins as soon as output comes, not only once it is pushed near the top: a later
    /// burst of more rows than the rest (seed 5's 72 rows over a rest of 48) then finds the viewport already up, rather
    /// than taking the place past the grid's top before any pin, where the window showed the grid's top for a frame.
    func testARestFarFromTheGridsTopPinsBeforeABurstPastIt() {
        var grid = GhosttyPaneGridScroll()
        grid.take(targetRows: 66)
        grid.rest(atRows: 48, targetRows: 66)
        XCTAssertTrue(grid.historyGrew(byRows: 1))
        XCTAssertEqual(grid.restRows, 47)
        XCTAssertTrue(grid.wantsPin, "a rest far from the grid's top waited for a burst to push it past")
        XCTAssertTrue(grid.pin(liftRows: 48))
        XCTAssertTrue(grid.pinnedFrameShown())
        XCTAssertFalse(grid.historyGrew(byRows: 72), "a burst moved a place the pinned viewport keeps")
        XCTAssertEqual(grid.takeRowsPastTop(), 0)
        XCTAssertFalse(grid.takePinOverrun())
    }

    /// Output pushing a rest anywhere in the grid has Ghostty's viewport go up ahead of it (`pin`), while frames drawn
    /// at the bottom still show the place: until a frame drawn at the moved viewport is on screen the rest stands and
    /// moves with them, and from that frame on the window's top is the pin's lift below the viewport's, which Ghostty
    /// keeps as output comes. Never further up than the travel, where a frame drawn there wouldn't cover the window.
    func testARestNearTheGridsTopPinsTheViewportAheadOfIt() {
        var grid = GhosttyPaneGridScroll()
        grid.take(targetRows: 33)
        grid.rest(atRows: 20, targetRows: 33)
        XCTAssertTrue(grid.historyGrew(byRows: 5))
        XCTAssertEqual(grid.restRows, 15)
        XCTAssertTrue(grid.wantsPin)
        XCTAssertFalse(grid.pin(liftRows: 34), "a frame drawn past the travel wouldn't cover the window")
        XCTAssertTrue(grid.pin(liftRows: 16))
        XCTAssertFalse(grid.wantsPin, "pinned twice")
        XCTAssertTrue(grid.pinAwaitsFrame)

        XCTAssertTrue(grid.historyGrew(byRows: 4), "a frame drawn at the bottom didn't move the rest")
        XCTAssertEqual(grid.restRows, 11)
        XCTAssertEqual(grid.takeRowsPastTop(), 0)
        XCTAssertFalse(grid.takePinOverrun())

        XCTAssertTrue(grid.pinnedFrameShown())
        XCTAssertNil(grid.restRows, "the place stayed a rest in the grid once the pinned frame showed it")
        XCTAssertEqual(grid.pinLiftRows, 16)
        XCTAssertFalse(grid.pinAwaitsFrame)
        XCTAssertFalse(grid.pinnedFrameShown(), "shown twice")
        XCTAssertFalse(grid.historyGrew(byRows: 3), "Ghostty keeps the pinned row as output comes")
        XCTAssertEqual(grid.pinLiftRows, 16)

        XCTAssertTrue(grid.unpin())
        XCTAssertNil(grid.pinLiftRows)
        XCTAssertFalse(grid.unpin())
    }

    /// A burst that pushes the rest past the grid's top before a frame at the pinned viewport came goes up into the
    /// history as before the pin, and is counted once (`takePinOverrun`).
    func testABurstPastThePinsHeadroomGoesUpIntoTheHistoryAsBefore() {
        var grid = GhosttyPaneGridScroll()
        grid.take(targetRows: 33)
        grid.rest(atRows: 10, targetRows: 33)
        XCTAssertTrue(grid.pin(liftRows: 11))
        XCTAssertTrue(grid.historyGrew(byRows: 14))
        XCTAssertNil(grid.restRows)
        XCTAssertNil(grid.pinLiftRows, "the pin stood after the place went past the grid's top")
        XCTAssertEqual(grid.takeRowsPastTop(), 4)
        XCTAssertTrue(grid.takePinOverrun())
        XCTAssertFalse(grid.takePinOverrun(), "counted twice")
        XCTAssertFalse(grid.pinnedFrameShown())
    }

    /// The user's own rest, following the bottom, a reset, the tall screen going off and a reset under a held frame
    /// each drop a pin. A held frame pins nothing.
    func testAPinGoesWithAnyNewPlace() {
        func pinned() -> GhosttyPaneGridScroll {
            var grid = GhosttyPaneGridScroll()
            grid.take(targetRows: 33)
            grid.rest(atRows: 10, targetRows: 33)
            grid.pin(liftRows: 11)
            return grid
        }
        var rested = pinned()
        rested.userRest(atRows: 20, targetRows: 33)
        XCTAssertNil(rested.pinLiftRows)
        var followed = pinned()
        XCTAssertTrue(followed.follow())
        XCTAssertNil(followed.pinLiftRows)
        var shown = pinned()
        shown.pinnedFrameShown()
        XCTAssertTrue(shown.follow(), "following from a pinned place changed nothing")
        XCTAssertNil(shown.pinLiftRows)
        var reset = pinned()
        reset.reset()
        XCTAssertNil(reset.pinLiftRows)
        var stopped = pinned()
        stopped.stopTraveling()
        XCTAssertNil(stopped.pinLiftRows)
        var held = pinned()
        held.pinnedFrameShown()
        held.freeze()
        held.reset()
        XCTAssertEqual(held.pinLiftRows, 11, "a reset under the hold applied before its end")
        XCTAssertTrue(held.thaw())
        XCTAssertNil(held.pinLiftRows)

        var frozen = GhosttyPaneGridScroll()
        frozen.take(targetRows: 33)
        frozen.rest(atRows: 10, targetRows: 33)
        frozen.freeze()
        XCTAssertFalse(frozen.wantsPin)
        XCTAssertFalse(frozen.pin(liftRows: 11))
    }

    /// From a drag's start to its rest no pin comes: the drag moves the viewport itself. The rest lets a rest in the
    /// grid pin again.
    func testADragHoldsOffAPinUntilItsRest() {
        var grid = GhosttyPaneGridScroll()
        grid.take(targetRows: 33)
        grid.rest(atRows: 10, targetRows: 33)
        XCTAssertTrue(grid.pin(liftRows: 11))
        grid.unpin()
        XCTAssertTrue(grid.holdPin())
        XCTAssertTrue(grid.isPinHeld)
        XCTAssertFalse(grid.holdPin(), "a second hold changed something")
        grid.historyGrew(byRows: 2)
        XCTAssertEqual(grid.restRows, 8)
        XCTAssertFalse(grid.wantsPin, "a rest in the grid wanted a pin under the finger")
        XCTAssertTrue(grid.releasePin())
        XCTAssertFalse(grid.releasePin(), "a second release changed something")
        XCTAssertTrue(grid.wantsPin)
        XCTAssertTrue(grid.pin(liftRows: 9))
    }

    /// Pinned ahead of a rest, the window's top is the lift below the viewport's top row: the offset and a kept place
    /// count from there.
    func testAPinnedPlaceIsTheLiftBelowTheViewportsTopRow() {
        var grid = GhosttyPaneGridScroll()
        grid.take(targetRows: 28)
        grid.rest(atRows: 5, targetRows: 28)
        grid.pin(liftRows: 6)
        let pinned = state(history: 40, offset: 39)
        XCTAssertEqual(GhosttyKeptScrollPosition(pinned, grid: grid), .rowsAboveBottom(23, cellOffset: 0),
                       "the place moved as the viewport went up ahead of it")
        grid.pinnedFrameShown()
        XCTAssertEqual(GhosttyKeptScrollPosition(pinned, grid: grid), .rowsAboveBottom(23, cellOffset: 0))
        let offset = GhosttyPaneScrollGeometry.contentOffsetY(
            for: pinned, cellHeight: cell, maxContentOffsetY: 68 * cell, gridTravel: 28 * cell, pinLift: 6 * cell
        )
        XCTAssertEqual(offset, 45 * cell, accuracy: 0.001)
    }

    /// Rows pushed into the history seen in Ghostty's state move a rest only with the next frame, which draws them
    /// moved. A place the user or a reset sets before it stands; under a held redraw frame they wait for its end.
    func testRowsPushedIntoTheHistoryMoveARestWithTheNextFrame() {
        var grid = GhosttyPaneGridScroll()
        grid.take(targetRows: 50)
        grid.rest(atRows: 10, targetRows: 50)
        grid.historyGrewBeforeFrame(byRows: 3)
        XCTAssertEqual(grid.restRows, 10, "the rest moved before the frame")
        grid.historyGrewBeforeFrame(byRows: 1)
        XCTAssertTrue(grid.frameShown())
        XCTAssertEqual(grid.restRows, 6)
        XCTAssertFalse(grid.frameShown(), "a second frame moved the rest again")

        var placed = grid
        placed.historyGrewBeforeFrame(byRows: 2)
        placed.rest(atRows: 4, targetRows: 50)
        XCTAssertFalse(placed.frameShown())
        XCTAssertEqual(placed.restRows, 4, "the frame moved the user's new place")

        var reset = grid
        reset.historyGrewBeforeFrame(byRows: 2)
        reset.reset()
        XCTAssertFalse(reset.frameShown())
        XCTAssertNil(reset.restRows)

        var held = grid
        held.historyGrewBeforeFrame(byRows: 2)
        held.freeze()
        XCTAssertFalse(held.frameShown(), "a frame under the hold moved the rest")
        XCTAssertEqual(held.restRows, 6)
        XCTAssertTrue(held.thaw())
        XCTAssertEqual(held.restRows, 4)

        var following = GhosttyPaneGridScroll()
        following.take(targetRows: 50)
        following.historyGrewBeforeFrame(byRows: 2)
        XCTAssertFalse(following.frameShown(), "following, the rest is the bottom")
    }

    /// The frame and the fallback for rows pushed into the history race on main. Whichever comes first moves the rest
    /// once; the other moves nothing. An older growth's fallback leaves a later growth for its own frame, and drops
    /// none of it.
    func testTheFrameAndTheFallbackMoveARestOnceWhicheverComesFirst() {
        var start = GhosttyPaneGridScroll()
        start.take(targetRows: 50)
        start.rest(atRows: 20, targetRows: 50)

        var frameFirst = start
        let first = frameFirst.historyGrewBeforeFrame(byRows: 3)
        XCTAssertTrue(frameFirst.frameShown())
        XCTAssertFalse(frameFirst.fallbackElapsed(generation: first))
        XCTAssertEqual(frameFirst.restRows, 17)

        var fallbackFirst = start
        let only = fallbackFirst.historyGrewBeforeFrame(byRows: 3)
        XCTAssertTrue(fallbackFirst.fallbackElapsed(generation: only))
        XCTAssertFalse(fallbackFirst.frameShown())
        XCTAssertEqual(fallbackFirst.restRows, 17)

        var staleAfterFrame = start
        let older = staleAfterFrame.historyGrewBeforeFrame(byRows: 3)
        XCTAssertTrue(staleAfterFrame.frameShown())
        let newer = staleAfterFrame.historyGrewBeforeFrame(byRows: 2)
        XCTAssertFalse(staleAfterFrame.fallbackElapsed(generation: older), "an older fallback moved the later rows")
        XCTAssertEqual(staleAfterFrame.restRows, 17)
        XCTAssertTrue(staleAfterFrame.frameShown())
        XCTAssertFalse(staleAfterFrame.fallbackElapsed(generation: newer))
        XCTAssertEqual(staleAfterFrame.restRows, 15)

        var twoBeforeAFrame = start
        let one = twoBeforeAFrame.historyGrewBeforeFrame(byRows: 3)
        let two = twoBeforeAFrame.historyGrewBeforeFrame(byRows: 2)
        XCTAssertFalse(twoBeforeAFrame.fallbackElapsed(generation: one))
        XCTAssertEqual(twoBeforeAFrame.restRows, 20)
        XCTAssertTrue(twoBeforeAFrame.fallbackElapsed(generation: two))
        XCTAssertEqual(twoBeforeAFrame.restRows, 15, "a growth was dropped or applied twice")
        XCTAssertFalse(twoBeforeAFrame.frameShown())
    }

    /// A clear or tmux's new size under a held redraw frame: the travel and the rest, which place the held picture,
    /// stay as they are until the hold ends, so the picture doesn't move under it. Then the reset applies and the
    /// next frame sets the travel.
    func testAHeldRedrawKeepsTheTravelAndTheRestUntilItEnds() {
        var grid = GhosttyPaneGridScroll()
        grid.take(targetRows: 28)
        grid.rest(atRows: 5, targetRows: 28)
        grid.freeze()
        grid.reset()
        XCTAssertEqual(grid.restRows, 5, "the reset moved the held picture down to the followed bottom")
        XCTAssertFalse(grid.awaitsRows)
        XCTAssertFalse(grid.take(targetRows: 3), "a frame under the hold shrank the travel")
        XCTAssertFalse(grid.take(targetRows: 40), "a frame under the hold grew the travel")
        XCTAssertFalse(grid.historyGrew(byRows: 2))
        XCTAssertEqual(grid.travelRows, 28)
        XCTAssertEqual(grid.restRows, 5)
        XCTAssertTrue(grid.thaw())
        XCTAssertNil(grid.restRows, "the hold's end didn't follow the bottom")
        XCTAssertTrue(grid.awaitsRows)
        XCTAssertTrue(grid.take(targetRows: 3))
        XCTAssertEqual(grid.travelRows, 3, "the first frame after the hold doesn't set the travel")

        // With no reset, rows pushed into the history under the hold move the rest once it ends.
        var pushed = GhosttyPaneGridScroll()
        pushed.take(targetRows: 28)
        pushed.rest(atRows: 10, targetRows: 28)
        pushed.freeze()
        pushed.historyGrew(byRows: 3)
        XCTAssertEqual(pushed.restRows, 10)
        XCTAssertTrue(pushed.thaw())
        XCTAssertEqual(pushed.restRows, 7)

        // A place put back under the hold (a clear's kept place) stands: the reset before it is dropped.
        var placed = GhosttyPaneGridScroll()
        placed.take(targetRows: 28)
        placed.freeze()
        placed.reset()
        placed.rest(atRows: 6, targetRows: placed.travelRows)
        XCTAssertFalse(placed.thaw(), "nothing waited for the hold's end")
        XCTAssertEqual(placed.restRows, 6)
        XCTAssertFalse(placed.awaitsRows)

        var idle = GhosttyPaneGridScroll()
        XCTAssertFalse(idle.thaw(), "no hold")
        idle.freeze()
        XCTAssertFalse(idle.thaw(), "a hold that waited for nothing")
        // A pane that never travels (the tall screen off): a reset under the hold waits for the next frame's rows,
        // and nothing moves at its end.
        idle.freeze()
        idle.reset()
        XCTAssertFalse(idle.thaw(), "a pane with no travel or rest moved at the hold's end")
        XCTAssertTrue(idle.awaitsRows)
    }

    /// A user's scroll that comes to rest under a held redraw frame (a scroll doesn't end the hold) keeps the reset
    /// that came under it: Ink cleared and reprinted a shorter screen, the user flicked back to the followed bottom,
    /// and the hold's end still follows the bottom with the next frame's smaller travel.
    func testAUserRestUnderAHoldKeepsTheResetThatCameUnderIt() {
        var grid = GhosttyPaneGridScroll()
        grid.take(targetRows: 28)
        grid.userRest(atRows: 5, targetRows: 28)
        grid.freeze()
        grid.reset()
        XCTAssertTrue(grid.userRest(atRows: nil, targetRows: 40), "the flick back to the bottom wasn't kept")
        XCTAssertNil(grid.restRows)
        XCTAssertEqual(grid.travelRows, 28, "a frame mid-reprint changed the travel under the hold")
        XCTAssertFalse(grid.thaw(), "the travel or the rest moved at the hold's end")
        XCTAssertTrue(grid.awaitsRows, "the reset under the hold was dropped")
        XCTAssertTrue(grid.take(targetRows: 12))
        XCTAssertEqual(grid.travelRows, 12, "the shorter screen's travel wasn't taken")

        // Rows pushed into the history under the hold still move a rest the user picked under it.
        var pushed = GhosttyPaneGridScroll()
        pushed.take(targetRows: 28)
        pushed.userRest(atRows: 10, targetRows: 28)
        pushed.freeze()
        pushed.historyGrew(byRows: 3)
        pushed.userRest(atRows: 12, targetRows: 3)
        XCTAssertEqual(pushed.travelRows, 28)
        XCTAssertTrue(pushed.thaw())
        XCTAssertEqual(pushed.restRows, 9)

        // With no hold, it is a rest.
        var free = GhosttyPaneGridScroll()
        free.take(targetRows: 28)
        free.reset()
        free.userRest(atRows: nil, targetRows: 12)
        XCTAssertEqual(free.travelRows, 12)
        XCTAssertFalse(free.awaitsRows)
    }

    // MARK: Rows above the followed bottom

    /// A kept place counts its rows up from the followed bottom: a rest in the grid region is the travel's rows
    /// below it, and a row of history adds the whole travel, so a reconnect or a clear puts back the same place.
    func testAKeptPlaceCountsRowsAboveTheFollowedBottom() {
        var grid = GhosttyPaneGridScroll()
        grid.take(targetRows: 28)
        XCTAssertEqual(GhosttyKeptScrollPosition(state(history: 40), grid: grid), .bottom)
        grid.rest(atRows: 5, targetRows: 28)
        XCTAssertEqual(GhosttyKeptScrollPosition(state(history: 40), grid: grid), .rowsAboveBottom(23, cellOffset: 0))
        let inHistory = GhosttySurfaceScrollState(total: len + 40, offset: 30, len: len, cellOffset: 0.5)
        XCTAssertEqual(GhosttyKeptScrollPosition(inHistory, grid: grid), .rowsAboveBottom(38, cellOffset: 0.5))
    }

    /// Putting a place back: rows within the travel rest in the grid region with Ghostty at its bottom; more go
    /// into the history; more than the history holds go to the followed bottom.
    func testAPlaceIsPutBackAcrossBothRegions() {
        var grid = GhosttyPaneGridScroll()
        grid.take(targetRows: 28)
        XCTAssertEqual(grid.place(rowsAboveFollowedBottom: 23, maxRow: 40).row, 40)
        XCTAssertEqual(grid.place(rowsAboveFollowedBottom: 23, maxRow: 40).gridRestRows, 5)
        XCTAssertEqual(grid.place(rowsAboveFollowedBottom: 28, maxRow: 40).gridRestRows, 0)
        XCTAssertEqual(grid.place(rowsAboveFollowedBottom: 38, maxRow: 40).row, 30)
        XCTAssertNil(grid.place(rowsAboveFollowedBottom: 38, maxRow: 40).gridRestRows)
        XCTAssertEqual(grid.place(rowsAboveFollowedBottom: 500, maxRow: 40).row, 40)
        XCTAssertNil(grid.place(rowsAboveFollowedBottom: 500, maxRow: 40).gridRestRows)
        // Each round trip is the same place.
        for rows in [UInt64(1), 5, 27, 28, 29, 60, 68] {
            let placed = grid.place(rowsAboveFollowedBottom: rows, maxRow: 40)
            var rested = grid
            rested.rest(atRows: placed.gridRestRows, targetRows: 28)
            let state = GhosttySurfaceScrollState(total: len + 40, offset: placed.row, len: len, cellOffset: 0)
            XCTAssertEqual(GhosttyKeptScrollPosition(state, grid: rested), .rowsAboveBottom(rows, cellOffset: 0))
        }
    }

    /// A reconnect's new terminal starts with a fresh grid scroll, nothing traveled yet. The kept anchor carries the
    /// old travel, so a place in the grid region goes back to the grid row it showed: in a short pane with no
    /// history (panel D) as above a history, not the travel's rows too high, or lost at the bottom.
    func testAReconnectPutsAGridPlaceBackIntoAFreshGridScroll() throws {
        var old = GhosttyPaneGridScroll()
        old.take(targetRows: 28)
        old.rest(atRows: 5, targetRows: 28)
        let anchor = GhosttyKeptScrollAnchor(
            position: GhosttyKeptScrollPosition(state(history: 0), grid: old), topRows: [], travelRows: old.travelRows
        )
        XCTAssertEqual(anchor.position, .rowsAboveBottom(23, cellOffset: 0))
        XCTAssertEqual(GhosttyKeptScrollAnchor(position: .bottom, topRows: []).travelRows, 0)
        for history in [UInt64(0), 40] {
            let fresh = GhosttyPaneGridScroll()
            let uncarried = fresh.place(rowsAboveFollowedBottom: 23, maxRow: history)
            XCTAssertNil(uncarried.gridRestRows, "with no travel the place can't be in the grid region")

            var grid = fresh
            XCTAssertTrue(grid.carry(travelRows: anchor.travelRows))
            let placed = grid.place(rowsAboveFollowedBottom: 23, maxRow: history)
            XCTAssertEqual(placed.row, history, "history \(history): Ghostty's viewport isn't at its bottom")
            XCTAssertEqual(placed.gridRestRows, 5, "history \(history): not the grid row it showed")
            grid.rest(atRows: placed.gridRestRows, targetRows: grid.travelRows)
            XCTAssertEqual(GhosttyKeptScrollPosition(state(history: history), grid: grid), anchor.position)
            // The new terminal's frames at its bottom: a smaller target leaves the travel, and the rest stays on its row.
            XCTAssertFalse(grid.take(targetRows: 20))
            XCTAssertEqual(grid.restRows, 5)
        }
        var grid = GhosttyPaneGridScroll()
        grid.carry(travelRows: 28)
        XCTAssertEqual(grid.place(rowsAboveFollowedBottom: 38, maxRow: 40).row, 30, "a history place is its rows less the travel")
        XCTAssertFalse(grid.carry(travelRows: 10), "a carried travel never shrinks the one there")
        XCTAssertEqual(grid.travelRows, 28)
    }

    /// A place's part row: kept in the history, and at the bottom row for a place no rows up, as before the tall
    /// grid; a rest in the grid region, or past the history, is on a whole row.
    func testAPlaceKeepsItsPartRow() {
        let fresh = GhosttyPaneGridScroll()
        let atBottom = fresh.place(rowsAboveFollowedBottom: 0, cellOffset: 0.4, maxRow: 40)
        XCTAssertEqual(atBottom.row, 40)
        XCTAssertEqual(atBottom.cellOffset, 0.4, "a place no rows up lost its part row")
        XCTAssertNil(atBottom.gridRestRows)
        XCTAssertEqual(fresh.place(rowsAboveFollowedBottom: 10, cellOffset: 0.4, maxRow: 40).cellOffset, 0.4)
        XCTAssertEqual(fresh.place(rowsAboveFollowedBottom: 41, cellOffset: 0.4, maxRow: 40).cellOffset, 0)
        var grid = fresh
        grid.take(targetRows: 28)
        XCTAssertEqual(grid.place(rowsAboveFollowedBottom: 5, cellOffset: 0.4, maxRow: 40).cellOffset, 0)
        XCTAssertEqual(grid.place(rowsAboveFollowedBottom: 38, cellOffset: 0.4, maxRow: 40).cellOffset, 0.4)
        XCTAssertEqual(grid.place(rowsAboveFollowedBottom: 0, cellOffset: 0.4, maxRow: 40).cellOffset, 0.4)
    }

    // MARK: Factor 1

    /// Today's size (the flag off, or a factor of 1): the window is the pane, nothing travels, and every mapping is
    /// today's, over the phones' row and pane heights and histories.
    func testAtAFactorOfOneTheMappingIsTodays() {
        var failures: [String] = []
        for scale in [CGFloat(2), 3] {
            for cellPixels in stride(from: 30, through: 80, by: 7) {
                for panePixels in [1120, 1882, 2100, 2436] {
                    let cell = CGFloat(cellPixels) / scale
                    let pane = CGFloat(panePixels) / scale
                    let len = UInt64(panePixels / cellPixels)
                    let windowHeight = GhosttyPaneScrollGeometry.scrollWindowHeight(
                        paneHeight: pane, screenBottom: pane, cellHeight: cell
                    )
                    if windowHeight != pane { failures.append("window \(windowHeight) of \(pane)") }
                    let lines = CGFloat(len) - 1
                    let frame = GhosttyFrameRows(
                        cursorTop: lines * cell, cursorBottom: (lines + 1) * cell, contentBottom: lines * cell
                    )
                    let travel = GhosttyPaneScrollGeometry.gridTravel(
                        rows: frame, followTarget: pane - cell / 2, windowHeight: windowHeight, surfaceHeight: pane,
                        cellHeight: cell
                    )
                    if travel != 0 { failures.append("travel \(travel) at cell \(cell) pane \(pane)") }
                    for history in [0, 1, 7, 143, 600] as [UInt64] {
                        let state = GhosttySurfaceScrollState(
                            total: len + history, offset: history / 2, len: len, cellOffset: 0.25
                        )
                        let today = GhosttyPaneScrollGeometry.documentHeight(
                            viewportHeight: pane, cellHeight: cell, state: state
                        )
                        let tall = GhosttyPaneScrollGeometry.documentHeight(
                            viewportHeight: windowHeight, cellHeight: cell, state: state, gridTravel: travel
                        )
                        if abs(today - tall) > 0.000_1 { failures.append("document \(tall), today \(today)") }
                        let maxOffset = max(0, today - pane)
                        let kept = GhosttySurfaceScrollState(total: len + history, offset: history / 2, len: len, cellOffset: 0)
                        if GhosttyKeptScrollPosition(kept, grid: GhosttyPaneGridScroll()) != GhosttyKeptScrollPosition(kept) {
                            failures.append("kept position at history \(history)")
                        }
                        for at in [state, GhosttySurfaceScrollState(total: len + history, offset: history, len: len, cellOffset: 0)] {
                            let todayOffset = GhosttyPaneScrollGeometry.contentOffsetY(
                                for: at, cellHeight: cell, maxContentOffsetY: maxOffset
                            )
                            let tallOffset = GhosttyPaneScrollGeometry.contentOffsetY(
                                for: at, cellHeight: cell, maxContentOffsetY: maxOffset, gridTravel: travel,
                                gridRest: 3 * cell
                            )
                            if todayOffset != tallOffset { failures.append("offset \(tallOffset), today \(todayOffset)") }
                        }
                        for offsetY in stride(from: 0, through: maxOffset + 2 * cell, by: max(cell / 3, maxOffset / 40)) {
                            let todayPosition = GhosttyPaneScrollGeometry.position(
                                forContentOffsetY: offsetY, cellHeight: cell, state: state, maxContentOffsetY: maxOffset
                            )
                            let tallPosition = GhosttyPaneScrollGeometry.position(
                                forContentOffsetY: offsetY, cellHeight: cell, state: state, maxContentOffsetY: maxOffset,
                                gridTravel: travel
                            )
                            if todayPosition != tallPosition {
                                failures.append("position \(String(describing: tallPosition)), today \(String(describing: todayPosition))")
                            }
                            let origin = GhosttyPaneScrollGeometry.surfaceOrigin(
                                forContentOffsetY: offsetY, maxContentOffsetY: maxOffset, gridTravel: travel
                            )
                            if origin != offsetY { failures.append("origin \(origin) at \(offsetY)") }
                        }
                    }
                }
            }
        }
        XCTAssertEqual(failures.count, 0, "factor 1 differs from today: \(failures.prefix(5))")
    }

    // MARK: The flag off

    /// With the tall flag off the container passes no travel and a fresh `GhosttyPaneGridScroll` (nothing travels,
    /// nothing rests in the grid). Every entry point then gives what the single-region mapping before the tall grid
    /// gave (`Before`, a copy of it), over offsets, histories, row counts, row heights and view heights, so the
    /// container behaves exactly as it did.
    func testWithTheFlagOffEveryMappingIsTheSingleRegionOne() {
        var failures: [String] = []
        var checked = 0
        let grid = GhosttyPaneGridScroll()
        // Typed in full: Xcode 26.4.1's type checker gives up on these mixed literals.
        let cells: [CGFloat] = [53.0 / 3, 20.333, 17, 40.0 / 3, 25]
        let views: [CGFloat] = [300, 559.333, 883.333, 884.1, 1000]
        let lens: [UInt64] = [1, 12, 33, 50, 51]
        let histories: [UInt64] = [0, 1, 2, 33, 143, 600]
        for cell in cells {
            for view in views {
                for len in lens {
                    for history in histories {
                        // The document and Ghostty's position for an offset depend on the history and the rows, not
                        // on where the viewport is.
                        let bottom = GhosttySurfaceScrollState(total: len + history, offset: history, len: len, cellOffset: 0)
                        let document = GhosttyPaneScrollGeometry.documentHeight(
                            viewportHeight: view, cellHeight: cell, state: bottom, gridTravel: nil
                        )
                        let before: CGFloat = Before.documentHeight(viewportHeight: view, cellHeight: cell, state: bottom)
                        if document != before { failures.append("document \(document), before \(before)") }
                        let maxOffset: CGFloat = max(0, before - view)
                        let lowest: CGFloat = -cell
                        let highest: CGFloat = maxOffset + 3 * cell
                        let step: CGFloat = cell / 4
                        for contentOffsetY in stride(from: lowest, through: highest, by: step) {
                            let position = GhosttyPaneScrollGeometry.position(
                                forContentOffsetY: contentOffsetY, cellHeight: cell, state: bottom,
                                maxContentOffsetY: maxOffset, gridTravel: 0
                            )
                            let positionBefore = Before.position(
                                forContentOffsetY: contentOffsetY, cellHeight: cell, state: bottom,
                                maxContentOffsetY: maxOffset
                            )
                            if position != positionBefore {
                                failures.append("position \(String(describing: position)), before \(String(describing: positionBefore)) at \(contentOffsetY)")
                            }
                            let origin = GhosttyPaneScrollGeometry.surfaceOrigin(
                                forContentOffsetY: contentOffsetY, maxContentOffsetY: maxOffset, gridTravel: 0
                            )
                            if origin != contentOffsetY { failures.append("origin \(origin) at \(contentOffsetY)") }
                            checked += 1
                        }
                        for offset in Set([0, history / 3, history / 2, history - min(history, 1), history]) {
                            for cellOffset in [0, 0.25, 0.999] {
                                let state = GhosttySurfaceScrollState(
                                    total: len + history, offset: offset, len: len, cellOffset: cellOffset
                                )
                                let offsetY = GhosttyPaneScrollGeometry.contentOffsetY(
                                    for: state, cellHeight: cell, maxContentOffsetY: maxOffset, gridTravel: 0,
                                    gridRest: grid.restRows.map { CGFloat($0) * cell }
                                )
                                let offsetBefore = Before.contentOffsetY(for: state, cellHeight: cell, maxContentOffsetY: maxOffset)
                                if offsetY != offsetBefore { failures.append("offset \(offsetY), before \(offsetBefore)") }
                                let kept = GhosttyKeptScrollPosition(state, grid: grid)
                                if kept != GhosttyKeptScrollPosition(state) { failures.append("kept \(kept)") }
                            }
                        }
                        for rows in [UInt64(0), 1, history / 2, history, history + 1, history + 40] {
                            for cellOffset in [0, 0.5] {
                                let placed = grid.place(rowsAboveFollowedBottom: rows, cellOffset: cellOffset, maxRow: history)
                                let before = Before.restore(rows: rows, cellOffset: cellOffset, maxRow: history)
                                if placed.row != before.row || placed.cellOffset != before.cellOffset || placed.gridRestRows != nil {
                                    failures.append("place \(rows) of \(history): \(placed), before \(before)")
                                }
                            }
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(checked, 100_000)
        XCTAssertEqual(failures.count, 0, "the flag off differs from before the tall grid: \(failures.prefix(5))")
    }

    /// The pane's scroll mapping before the tall grid (at ef2e4120), copied as it was: the reference the flag-off
    /// sweep compares with. The helpers it calls (`wholeRowsIfNearlyWhole`, `isAtBottom`) are unchanged since.
    private enum Before {
        static func documentHeight(viewportHeight: CGFloat, cellHeight: CGFloat, state: GhosttySurfaceScrollState) -> CGFloat {
            guard viewportHeight.isFinite, viewportHeight > 0 else { return 1 }
            guard cellHeight.isFinite, cellHeight > 0 else { return viewportHeight }

            let gridHeight = CGFloat(state.total) * cellHeight
            let viewportGridHeight = CGFloat(state.len) * cellHeight
            let padding = max(0, viewportHeight - viewportGridHeight)
            return max(viewportHeight, gridHeight + padding)
        }

        static func contentOffsetY(
            for state: GhosttySurfaceScrollState,
            cellHeight: CGFloat,
            maxContentOffsetY: CGFloat
        ) -> CGFloat {
            guard cellHeight.isFinite, cellHeight > 0 else { return 0 }

            let row = min(state.offset, state.maxRow)
            if row == state.maxRow {
                return max(maxContentOffsetY, 0)
            }
            let cellOffset = row == state.maxRow
                ? 0
                : min(max(state.cellOffset, 0), 0.999_999_999)
            let rawOffset = (CGFloat(row) + CGFloat(cellOffset)) * cellHeight
            return min(max(rawOffset, 0), max(maxContentOffsetY, 0))
        }

        static func position(
            forContentOffsetY contentOffsetY: CGFloat,
            cellHeight: CGFloat,
            state: GhosttySurfaceScrollState,
            maxContentOffsetY: CGFloat
        ) -> GhosttyPaneScrollPosition? {
            guard cellHeight.isFinite, cellHeight > 0 else { return nil }

            let clampedOffset = min(max(contentOffsetY, 0), max(maxContentOffsetY, 0))
            let maxRow = state.maxRow
            let rows = GhosttyPaneScrollGeometry.wholeRowsIfNearlyWhole(clampedOffset / cellHeight)
            let rowDouble = rows.rounded(.down)
            guard rowDouble < CGFloat(maxRow),
                  !GhosttyPaneScrollGeometry.isAtBottom(
                      contentOffsetY: clampedOffset, cellHeight: cellHeight, maxContentOffsetY: maxContentOffsetY
                  )
            else {
                return GhosttyPaneScrollPosition(row: maxRow, cellOffset: 0)
            }

            let row = min(UInt64(max(rowDouble, 0)), maxRow)
            let fractional = Double(rows - rowDouble)
            return GhosttyPaneScrollPosition(
                row: row,
                cellOffset: min(max(fractional, 0), 0.999_999_999)
            )
        }

        /// `GhosttyManagedSurface.restore(_:)`'s viewport place for `rows` above the bottom.
        static func restore(rows: UInt64, cellOffset: Double, maxRow: UInt64) -> (row: UInt64, cellOffset: Double) {
            rows > maxRow ? (maxRow, 0) : (maxRow - rows, cellOffset)
        }
    }
}
