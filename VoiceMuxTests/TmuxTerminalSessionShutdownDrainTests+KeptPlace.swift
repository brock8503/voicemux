import UIKit
import XCTest
@testable import VoiceMux

/// A program repaints itself (an erase of the screen and the history and all its rows again, in one chunk) while
/// the user is up in the pane's history. The terminal keeps the place (`GhosttyKeptPlace`); the pane's scroll
/// container takes it from the terminal and carries the finger on from it. Each test reads what is drawn at the
/// top of the pane's window (`KeptPlaceScene.drawnTop`), not only the model.
extension TmuxTerminalSessionShutdownDrainTests {
    /// A slow drag. The reprint has 40 more rows at its top, so every row has a new number, and the terminal has
    /// put the place back before main hears of anything, as it does for a repaint inside a synchronized update.
    /// The finger's next move goes on from the rows it was on, not from the old number of its row.
    func testASlowDragAcrossAClearAndReprintGoesOnFromItsRows() async throws {
        let scene = try await keptPlaceScene()
        defer { scene.fixture.window.isHidden = true }
        scene.beginDrag()
        scene.scroll(upRows: 2.5)
        scene.showFrame()
        let before = try scene.drawnTop()
        let place = scene.engineState

        scene.feed(KeptPlaceScene.repaint(early: 40, lines: 1...200))
        scene.engineRestores(row: place.offset + 40, cellOffset: place.cellOffset)
        scene.scroll(upRows: 0.5)
        scene.showFrame()
        XCTAssertEqual(try scene.drawnTop(), before - 0.5, accuracy: 0.05, "the finger's move landed on other rows")

        await scene.settle(self)
        scene.showFrame()
        XCTAssertEqual(try scene.drawnTop(), before - 0.5, accuracy: 0.05, "the clear's note moved the rows")
        scene.scroll(upRows: 1)
        scene.showFrame()
        XCTAssertEqual(try scene.drawnTop(), before - 1.5, accuracy: 0.05, "the drag went on from other rows")
        XCTAssertEqual(scene.managed.scrollState.total, place.total + 40)

        scene.container.removeFromSuperview()
        await scene.fixture.session.shutdown()
    }

    /// A finger down and still. Main hears of the clear while the place is pending: nothing moves the viewport or
    /// the scroll. The reprint has 20 fewer rows at its top; once the place is back the same rows are drawn, still
    /// there 2 s later, and the finger's first move goes on from them.
    func testAStillFingerAcrossAClearKeepsItsRowsForTwoSeconds() async throws {
        let scene = try await keptPlaceScene()
        defer { scene.fixture.window.isHidden = true }
        scene.beginDrag()
        scene.showFrame()
        let before = try scene.drawnTop()
        let place = scene.engineState
        let offsetY = scene.scrollView.contentOffset.y
        let sets = scene.managed.viewportSetsForTesting

        scene.enginePends(at: place)
        scene.feed(KeptPlaceScene.repaint(lines: 21...200))
        await scene.settle(self)
        XCTAssertEqual(scene.managed.scrollState, place, "the pane left the place the terminal keeps")
        XCTAssertEqual(scene.scrollView.contentOffset.y, offsetY, accuracy: 0.01)
        XCTAssertEqual(scene.managed.viewportSetsForTesting, sets, "the app moved the viewport under a kept place")

        scene.engineRestores(row: place.offset - 20, cellOffset: place.cellOffset)
        scene.managed.terminalDidChange()
        scene.showFrame()
        XCTAssertEqual(try scene.drawnTop(), before, accuracy: 0.05, "the place put back drew other rows")
        try await Task.sleep(for: .milliseconds(2_100))
        await scene.settle(self)
        scene.showFrame()
        XCTAssertEqual(try scene.drawnTop(), before, accuracy: 0.05, "the rows moved under a still finger")
        scene.scroll(upRows: 1)
        scene.showFrame()
        XCTAssertEqual(try scene.drawnTop(), before - 1, accuracy: 0.05, "the finger's first move left its rows")

        scene.container.removeFromSuperview()
        await scene.fixture.session.shutdown()
    }

    /// A coast after the finger lifted. The reprint has the same number of rows, with the place's rows 2 further
    /// down (the terminal finds them by their text). The coast's next step goes on from them and is still a coast.
    func testACoastAcrossAClearGoesOnFromItsRows() async throws {
        let scene = try await keptPlaceScene()
        defer { scene.fixture.window.isHidden = true }
        scene.beginDrag()
        scene.scroll(upRows: 3)
        scene.container.scrollViewDidEndDragging(scene.scrollView, willDecelerate: true)
        scene.scroll(upRows: 1.25)
        scene.showFrame()
        let before = try scene.drawnTop()
        let place = scene.engineState

        scene.feed(KeptPlaceScene.repaint(early: 2, lines: 1...198))
        scene.engineRestores(row: place.offset + 2, cellOffset: place.cellOffset)
        scene.scroll(upRows: 0.75)
        scene.showFrame()
        XCTAssertEqual(try scene.drawnTop(), before - 0.75, accuracy: 0.05, "the coast's step landed on other rows")
        await scene.settle(self)
        XCTAssertTrue(scene.container.isScrolling(), "the place put back ended the coast")
        scene.scroll(upRows: 2)
        scene.showFrame()
        XCTAssertEqual(try scene.drawnTop(), before - 2.75, accuracy: 0.05, "the coast went on from other rows")

        scene.container.scrollViewDidEndDecelerating(scene.scrollView)
        scene.showFrame()
        XCTAssertEqual(try scene.drawnTop(), before - 2.75, accuracy: 0.05, "the coast's rest moved the rows")

        scene.container.removeFromSuperview()
        await scene.fixture.session.shutdown()
    }

    /// The reprint is too short to hold the place, 80 lines for a place 60 rows above the bottom of 200: the
    /// terminal drops it, pending ending with nothing put back. The pane stays at the bottom, under a finger too:
    /// nothing scrolls it back up by the old count of rows, and the bottom's rows are drawn.
    func testAPlaceTheTerminalDropsLeavesThePaneAtTheBottom() async throws {
        let scene = try await keptPlaceScene()
        defer { scene.fixture.window.isHidden = true }
        scene.beginDrag()
        scene.showFrame()
        let place = scene.engineState

        scene.enginePends(at: place)
        scene.feed(KeptPlaceScene.repaint(lines: 1...80))
        await scene.settle(self)
        XCTAssertEqual(scene.managed.scrollState, place, "the pane left the place while it was pending")
        let sets = scene.managed.viewportSetsForTesting
        scene.engineDrops()
        await scene.settle(self)
        scene.showFrame()

        XCTAssertEqual(scene.managed.viewportSetsForTesting, sets, "the app scrolled a dropped place back up")
        XCTAssertEqual(scene.engineState.rowsAboveBottom, 0, "the terminal's viewport left the bottom")
        XCTAssertEqual(scene.managed.scrollState.rowsAboveBottom, 0)
        let bottomLine = Double(scene.engineState.maxRow + 1)
        XCTAssertEqual(try scene.drawnTop(), bottomLine, accuracy: 0.05, "the bottom's rows aren't drawn")

        scene.container.removeFromSuperview()
        await scene.fixture.session.shutdown()
    }

    /// At rest, as today: the place is back after the reprint, here with 40 more rows at its top, and the same
    /// rows are drawn once the clear's held frame goes.
    func testAClearAtRestWithThePlaceKeptDrawsTheSameRows() async throws {
        let scene = try await keptPlaceScene()
        defer { scene.fixture.window.isHidden = true }
        scene.showFrame()
        let before = try scene.drawnTop()
        let place = scene.engineState

        scene.feed(KeptPlaceScene.repaint(early: 40, lines: 1...200))
        scene.engineRestores(row: place.offset + 40, cellOffset: place.cellOffset)
        await scene.settle(self)
        try await scene.waitForNoHeldFrame()
        await scene.settle(self)
        scene.showFrame()

        XCTAssertEqual(try scene.drawnTop(), before, accuracy: 0.05, "the pane at rest drew other rows")
        XCTAssertEqual(scene.managed.scrollState.rowsAboveBottom, 60)

        scene.container.removeFromSuperview()
        await scene.fixture.session.shutdown()
    }

    /// The tall screen, with the finger inside the grid's travel: Ghostty's viewport is at its bottom there, so the
    /// terminal keeps no place, and the pane's own (the travel, and the offset in it) must stand. A clear under
    /// the finger leaves the tall grid's scroll as it is, and the same rows are drawn, also once the finger lifts.
    func testAFingerInTheTallGridsTravelAcrossAClearKeepsItsRows() async throws {
        let scene = try await keptPlaceScene(tallWindow: 400)
        defer { scene.fixture.window.isHidden = true }
        let travel = scene.managed.gridScroll.travelRows
        XCTAssertGreaterThan(travel, 6, "the pane has no travel to put a finger in")
        scene.beginDrag()
        scene.scroll(upRows: 5)
        XCTAssertEqual(scene.engineState.rowsAboveBottom, 0, "the finger left the grid's travel")
        scene.showFrame()
        let before = try scene.drawnTop()

        scene.feed(KeptPlaceScene.repaint(lines: 1...200))
        await scene.settle(self)
        try await scene.waitForNoHeldFrame()
        await scene.settle(self)
        scene.showFrame()
        XCTAssertEqual(scene.managed.gridScroll.travelRows, travel)
        XCTAssertFalse(scene.managed.gridScroll.awaitsRows, "the clear reset the tall grid's scroll under a finger")
        XCTAssertEqual(try scene.drawnTop(), before, accuracy: 0.05, "the rows under the finger moved")

        scene.container.scrollViewDidEndDragging(scene.scrollView, willDecelerate: false)
        scene.showFrame()
        XCTAssertEqual(try scene.drawnTop(), before, accuracy: 0.05, "the rows moved as the finger lifted")

        scene.container.removeFromSuperview()
        await scene.fixture.session.shutdown()
    }
}
