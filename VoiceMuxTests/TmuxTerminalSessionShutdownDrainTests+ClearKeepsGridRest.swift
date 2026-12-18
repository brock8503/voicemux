@testable import VoiceMux
import XCTest

@MainActor
extension TmuxTerminalSessionShutdownDrainTests {
    /// A rest in the tall grid's travel leaves Ghostty's viewport at its bottom, so nothing keeps that place over a
    /// clear: the clear leaves the rest where the user put it, with no frame held (the rest is scrolled up) or under a
    /// hold already up, rather than moving the pane to its bottom under the user (the tall ScrollReplay's 4 to 6 row
    /// rests moved by a reprint).
    func testAClearLeavesARestInTheGridWhereTheUserPutIt() async throws {
        let (fixture, surface) = try await makeGridFixture()
        defer { fixture.window.isHidden = true }
        let renderer = fixture.surface.renderer
        renderer.clearHopLimit = GhosttyRedrawSettle.clearHopLimit
        surface.updateGridScroll { $0.rest(atRows: 10, targetRows: 20) }
        XCTAssertEqual(surface.scrollState.offset, surface.scrollState.maxRow, "the viewport left its bottom")

        let now = ContinuousClock.now
        XCTAssertEqual(renderer.noteCleared(scannedAt: now - .seconds(1), now: now), .scrolledUp)
        XCTAssertEqual(surface.gridScroll.restRows, 10, "a clear moved the rest")
        XCTAssertEqual(surface.gridScroll.travelRows, 20, "a clear moved the travel")
        XCTAssertFalse(surface.gridScroll.awaitsRows, "the reprint's first frame would shrink the travel")

        surface.beginRedrawSettle(.paneSwitch) { surface.currentFrame() }
        XCTAssertTrue(surface.isHoldingRedraw)
        XCTAssertEqual(renderer.noteCleared(scannedAt: .now, now: .now), .holding)
        surface.endRedrawSettleForInactiveScene()
        XCTAssertFalse(surface.isHoldingRedraw)
        XCTAssertEqual(surface.gridScroll.restRows, 10, "the end of the hold over the clear moved the rest")
        XCTAssertEqual(surface.gridScroll.travelRows, 20)

        await fixture.session.shutdown()
    }

    /// At the followed bottom a clear still starts the grid again from the reprint's rows.
    func testAClearAtTheFollowedBottomStillTakesTheReprintsTravel() async throws {
        let (fixture, surface) = try await makeGridFixture()
        defer { fixture.window.isHidden = true }
        let renderer = fixture.surface.renderer
        renderer.clearHopLimit = GhosttyRedrawSettle.clearHopLimit
        XCTAssertNil(surface.gridScroll.restRows)

        let now = ContinuousClock.now
        XCTAssertEqual(renderer.noteCleared(scannedAt: now - .seconds(1), now: now), .late)
        XCTAssertTrue(surface.gridScroll.awaitsRows, "the reprint's rows won't set the travel")

        await fixture.session.shutdown()
    }
}
