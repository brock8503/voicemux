import UIKit
import XCTest

@testable import VoiceMux

/// A program repaints itself (an erase of the screen and the history and all its rows again) while a pin goes back
/// (`GhosttyManagedSurface.returnPinIfIdle`): Ghostty's viewport already left the pinned row for the place's own
/// row, up in the history, and no frame drawn there is on screen yet (`GhosttyPaneGridScroll.pinReturnRow`). The
/// terminal keeps that place across the erase (`GhosttyKeptPlace`), so the clear resets nothing in the tall grid
/// (`resetGridScrollAfterClear`), and the return's row, a number from before the erase, is still set when the
/// place comes back with its rows numbered anew. The return must end at the place put back: no pin, no rest
/// counted from the old row against the new history, and nothing reporting the old row.
extension TmuxTerminalSessionShutdownDrainTests {
    /// The reprint has 40 more rows at its top, and the terminal put the place back before main heard of the
    /// clear. The first frame drawn at the place put back ends the return there.
    func testAClearAsAPinGoesBackEndsTheReturnAtTheRowsPutBack() async throws {
        let scene = try await pinReturnClearScene()
        defer { scene.fixture.window.isHidden = true }
        scene.feed(scene.repaint(shift: 40))
        let row = scene.engineRestores(shift: 40)
        await scene.settle(self)
        scene.showFrame()
        scene.assertAtKeptPlace(row: row)
        await scene.fixture.session.shutdown()
    }

    /// The reprint has 25 fewer rows at its top, so the place's old row number is past the new history's end, by
    /// less than the grid travels. Ending the return from that number would leave a rest in the grid under a
    /// viewport that is up in the history.
    func testAClearAsAPinGoesBackLeavesNoRestCountedInTheOldRows() async throws {
        let scene = try await pinReturnClearScene()
        defer { scene.fixture.window.isHidden = true }
        let travel = scene.surface.gridScroll.travelRows
        let newMaxRow = scene.before.maxRow - 25
        XCTAssertGreaterThanOrEqual(scene.place, newMaxRow, "the old row isn't past the new history's end")
        XCTAssertLessThan(scene.place - newMaxRow, travel, "the old row is past the grid's travel too")
        scene.feed(scene.repaint(shift: -25))
        let row = scene.engineRestores(shift: -25)
        await scene.settle(self)
        scene.showFrame()
        scene.assertAtKeptPlace(row: row)
        await scene.fixture.session.shutdown()
    }

    /// The reprint has as many fewer rows at its top as the pin's lift: the place put back has the number the
    /// pinned row had before the erase. Its frame is drawn at that number, and must still end the return.
    func testAPlacePutBackAtThePinnedRowsOldNumberStillEndsTheReturn() async throws {
        let scene = try await pinReturnClearScene()
        defer { scene.fixture.window.isHidden = true }
        let lift = Int(scene.place - scene.pinnedRow)
        scene.feed(scene.repaint(shift: -lift))
        let row = scene.engineRestores(shift: -lift)
        XCTAssertEqual(row, scene.pinnedRow)
        await scene.settle(self)
        scene.showFrame()
        scene.assertAtKeptPlace(row: row)
        await scene.fixture.session.shutdown()
    }

    /// Main hears of the clear while the place is pending: the pane stays at the place from before the erase.
    /// Once the place is back, with 40 more rows above it, the pane reports the rows put back even before a frame
    /// drawn there shows, and that frame leaves it there.
    func testAPinsReturnAcrossAPendingPlaceReportsNoOldRowOnceThePlaceIsBack() async throws {
        let scene = try await pinReturnClearScene()
        defer { scene.fixture.window.isHidden = true }
        let surface = scene.surface
        scene.enginePends()
        scene.feed(scene.repaint(shift: 40))
        await scene.settle(self)
        XCTAssertEqual(surface.scrollState, scene.before, "the pane left the place the terminal keeps")
        XCTAssertEqual(surface.rowsAboveFollowedBottom, scene.rowsUp, "the place moved while it was pending")

        let row = scene.engineRestores(shift: 40)
        surface.terminalDidChange()
        XCTAssertEqual(surface.scrollState.offset, row, "the pane didn't read the place put back")
        XCTAssertEqual(
            surface.placeScrollState, surface.scrollState, "a row from before the erase is still reported"
        )
        XCTAssertEqual(surface.rowsAboveFollowedBottom, scene.rowsUp, "the place is counted from the old row")
        scene.showFrame()
        scene.assertAtKeptPlace(row: row)
        await scene.fixture.session.shutdown()
    }

    /// A finger: the drag's start puts the place without the pin (`settlePinForDrag`), which ends a return under
    /// way, so a clear under the finger finds no row from before it.
    func testADragStartEndsAPinsReturnSoAClearFindsNone() async throws {
        let scene = try await pinReturnClearScene()
        defer { scene.fixture.window.isHidden = true }
        let surface = scene.surface
        surface.settlePinForDrag()
        surface.updateGridScroll { $0.holdPin() }
        scene.assertAtKeptPlace(row: scene.place)
        await scene.fixture.session.shutdown()
    }

    /// The grid fixture pinned by output, 30 more lines taking the place up into the history, and the pin's return
    /// begun: Ghostty's viewport at the place's own row, the pinned frame still the one on screen.
    func pinReturnClearScene() async throws -> PinReturnClearScene {
        let (fixture, surface) = try await makeGridFixture()
        let savedIdle = GhosttyManagedSurface.pinIdleReturn
        addTeardownBlock { @MainActor in GhosttyManagedSurface.pinIdleReturn = savedIdle }
        // No timer of the pin's own sends it back: the scene does, once.
        GhosttyManagedSurface.pinIdleReturn = 3600
        try await pinWithOutput(fixture, surface)
        try await pumpLines(fixture, surface, 30)
        surface.rendererShowedFrame(scroll: surface.scrollState)
        let pinnedRow = surface.scrollState.offset
        let place = try XCTUnwrap(surface.gridScroll.pinPlaceRow(pinnedRow: pinnedRow))
        let rowsUp = surface.rowsAboveFollowedBottom
        XCTAssertLessThan(place, surface.scrollState.maxRow, "the place isn't up in the history")
        XCTAssertGreaterThan(place, pinnedRow, "the pin has no lift to go back by")

        GhosttyManagedSurface.pinIdleReturn = 0
        surface.returnPinIfIdle()
        GhosttyManagedSurface.pinIdleReturn = 3600
        XCTAssertEqual(surface.gridScroll.pinReturnRow, pinnedRow, "the pin's return didn't begin")
        XCTAssertEqual(surface.scrollState.offset, place, "Ghostty's viewport didn't go to the place's row")
        XCTAssertEqual(surface.rowsAboveFollowedBottom, rowsUp, "the place moved as the return began")
        return PinReturnClearScene(
            fixture: fixture, surface: surface, pinnedRow: pinnedRow, place: place, rowsUp: rowsUp,
            before: surface.scrollState
        )
    }
}

/// A pin's return under way in the drain tests' grid fixture, with the terminal's side of the kept place played
/// through the surface's stub as `KeptPlaceScene` plays it. No scroll container: the tests show each frame
/// themselves (`showFrame`), so none comes in between.
@MainActor
struct PinReturnClearScene {
    let fixture: TmuxTerminalSessionShutdownDrainTests.NativeFixture
    let surface: GhosttyManagedSurface
    /// The row the pin's frames were drawn at, numbered before the erase.
    let pinnedRow: UInt64
    /// The place's own row, the pinned row plus the pin's lift, numbered before the erase.
    let place: UInt64
    /// The place in rows above the followed bottom, which no reprint here changes.
    let rowsUp: UInt64
    /// The scroll state as the return began: Ghostty's viewport at `place`.
    let before: GhosttySurfaceScrollState

    var controller: TmuxSessionController { fixture.session.controller }

    /// The scroll state of the real terminal, whatever the stub tells the surface.
    var engineState: GhosttySurfaceScrollState { surface.controlSurface.interactionState().scrollState }

    /// A repaint of every line the pane has, in one synchronized update: with `shift` rows more at its top, or,
    /// below zero, that many fewer. Every row left has its number moved by `shift`.
    func repaint(shift: Int) -> Data {
        let lines = Int(before.total) - 1
        return KeptPlaceScene.repaint(early: max(shift, 0), lines: (1 + max(-shift, 0))...lines)
    }

    /// Feeds `chunk` and waits for the terminal to have it, without a turn of main.
    func feed(_ chunk: Data) {
        controller.pump(chunk)
        controller.queue.sync {}
    }

    /// The terminal keeps the place across the erase to come, and tells the scroll state from before it.
    func enginePends() {
        surface.keptPlaceTracker.stub = GhosttyKeptPlaceStub(
            place: GhosttyKeptPlace(pending: true, restores: 0), pendingState: before
        )
    }

    /// The terminal puts the place back in the history printed again, at its old row moved by `shift`, and counts
    /// it. Returns that row. Fails when the real terminal's history isn't the one the test counts on.
    @discardableResult
    func engineRestores(shift: Int, file: StaticString = #filePath, line: UInt = #line) -> UInt64 {
        let row = UInt64(Int(place) + shift)
        // A read first: the real terminal puts its own kept place back at a read, and until then a scroll would
        // move that place, by a row counted in the numbers from before the erase, and not the viewport.
        _ = engineState
        _ = surface.controlSurface.scrollToPosition(row: row, cellOffset: 0)
        let restores = surface.keptPlaceTracker.stub?.place.restores ?? 0
        surface.keptPlaceTracker.stub = GhosttyKeptPlaceStub(
            place: GhosttyKeptPlace(pending: false, restores: restores &+ 1), pendingState: nil
        )
        let engine = engineState
        XCTAssertEqual(engine.offset, row, "the real viewport isn't at the place put back", file: file, line: line)
        XCTAssertEqual(
            Int(engine.maxRow), Int(before.maxRow) + shift, "the reprint's history isn't the one counted on",
            file: file, line: line
        )
        return row
    }

    /// Lets what the controller and the terminal sent reach main, the clear's note and the terminal's changes.
    func settle(_ test: TmuxTerminalSessionShutdownDrainTests) async {
        for _ in 0..<3 {
            await test.drain(controller)
            surface.terminalDidChange()
        }
    }

    /// The renderer's next frame is on screen, drawn at the viewport the surface last read.
    func showFrame() {
        surface.rendererShowedFrame(scroll: surface.scrollState)
    }

    /// The return is over and the place is the terminal's own, at `row`: no pin, no rest in the grid, nothing
    /// placed or counted at another row, and as many rows above the followed bottom as before the clear.
    func assertAtKeptPlace(row: UInt64, file: StaticString = #filePath, line: UInt = #line) {
        let grid = surface.gridScroll
        XCTAssertNil(grid.pinReturnRow, "the pin's return never ended", file: file, line: line)
        XCTAssertNil(grid.pinLiftRows, "the pin outlived its return", file: file, line: line)
        XCTAssertNil(grid.restRows, "a rest in the grid under a viewport up in the history", file: file, line: line)
        XCTAssertEqual(surface.scrollState.offset, row, "the viewport left the place", file: file, line: line)
        XCTAssertEqual(
            surface.placeScrollState, surface.scrollState, "the place is reported at another row",
            file: file, line: line
        )
        XCTAssertEqual(
            surface.rowsAboveFollowedBottom, rowsUp, "the place isn't the rows it was", file: file, line: line
        )
    }
}
