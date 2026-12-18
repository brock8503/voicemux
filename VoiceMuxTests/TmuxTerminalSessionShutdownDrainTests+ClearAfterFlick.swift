@testable import VoiceMux
import XCTest

/// A flick over a pane that repaints itself whole (the pipeline dashboard's clear every 1.5 s): a clear that lands
/// while the scroll coasts, or after it settles in the slide's room, leaves the pane where the user's scroll puts it.
@MainActor
extension TmuxTerminalSessionShutdownDrainTests {
    /// A clear while the user's scroll is under way, from the followed bottom: the reprint's first frame, partway
    /// through its rows, would set a smaller travel under the coast and move the rows under it. The reset waits for
    /// the scroll's rest, and a rest in the grid then stays as for any clear.
    func testAClearMidCoastLeavesTheTravelUnderTheScrollUntilItRests() async throws {
        let (fixture, surface) = try await makeGridFixture()
        defer { fixture.window.isHidden = true }
        let renderer = fixture.surface.renderer
        renderer.clearHopLimit = GhosttyRedrawSettle.clearHopLimit
        XCTAssertEqual(surface.gridScroll.travelRows, 20)
        surface.updateGridScroll { $0.holdPin() }

        let now = ContinuousClock.now
        renderer.noteCleared(scannedAt: now - .seconds(1), now: now)
        surface.updateGridScroll { $0.take(targetRows: 6) }
        XCTAssertEqual(surface.gridScroll.travelRows, 20, "a clear mid-coast shrank the travel under the scroll")

        surface.updateGridScroll { $0.userRest(atRows: 8, targetRows: 20) }
        surface.updateGridScroll { $0.releasePin() }
        XCTAssertEqual(surface.gridScroll.restRows, 8, "the coast's rest moved")
        XCTAssertEqual(surface.gridScroll.travelRows, 20)
        XCTAssertFalse(surface.gridScroll.awaitsRows, "the next frame would move the rest's travel")

        await fixture.session.shutdown()
    }

    /// A coast through a clear that ends at the followed bottom: the rest takes the reprint's travel from the frame on
    /// screen, smaller or not, as the clear's reset asks.
    func testAClearMidCoastEndingAtTheBottomTakesTheReprintsTravel() async throws {
        let (fixture, surface) = try await makeGridFixture()
        defer { fixture.window.isHidden = true }
        let renderer = fixture.surface.renderer
        renderer.clearHopLimit = GhosttyRedrawSettle.clearHopLimit
        surface.updateGridScroll { $0.holdPin() }

        let now = ContinuousClock.now
        renderer.noteCleared(scannedAt: now - .seconds(1), now: now)
        surface.updateGridScroll { $0.take(targetRows: 12) }
        surface.updateGridScroll { $0.userRest(atRows: nil, targetRows: 12) }
        surface.updateGridScroll { $0.releasePin() }
        XCTAssertNil(surface.gridScroll.restRows)
        XCTAssertEqual(surface.gridScroll.travelRows, 12, "the bottom rest kept the travel from before the clear")
        XCTAssertFalse(surface.gridScroll.awaitsRows)

        await fixture.session.shutdown()
    }

    /// A flick that settles in the slide's room (`GhosttyPaneGridScroll.slideRestRows`): a clear leaves that rest,
    /// rather than moving the pane to its slid bottom under the user.
    func testAClearLeavesARestInTheSlidesRoom() async throws {
        let (fixture, surface) = try await makeGridFixture()
        defer { fixture.window.isHidden = true }
        let renderer = fixture.surface.renderer
        renderer.clearHopLimit = GhosttyRedrawSettle.clearHopLimit
        surface.updateGridScroll { $0.restInSlide(rows: 3) }

        let now = ContinuousClock.now
        renderer.noteCleared(scannedAt: now - .seconds(1), now: now)
        XCTAssertEqual(surface.gridScroll.slideRestRows, 3, "a clear dropped the rest in the slide's room")

        await fixture.session.shutdown()
    }

    /// A rest in the grid has Ghostty's viewport stop at the place's row rather than follow its bottom past it (the
    /// follow limit). A clear and its reprint are no output past the place: the limit, which the clear leaves on
    /// some row of the reprint, would stop the viewport partway up the reprint's history, and its frame would read as
    /// output that took the place past the grid's top, dropping the rest for that row (the jump where a flick
    /// settled over the pipeline dashboard). The viewport follows the reprint's bottom and the rest stays.
    func testAClearAndItsReprintLeaveTheViewportAtTheBottomUnderARestInTheGrid() async throws {
        let (fixture, surface) = try await makeGridFixture()
        defer { fixture.window.isHidden = true }
        surface.updateGridScroll { $0.rest(atRows: 12, targetRows: 20) }
        surface.rendererShowedFrame(scroll: surface.scrollState)
        XCTAssertGreaterThanOrEqual(surface.scrollState.offset, surface.scrollState.maxRow)
        XCTAssertNotNil(surface.followLimitRow, "the rest in the grid set no follow limit")

        let controller = try XCTUnwrap(fixture.session.controller)
        let rows = (0..<120).map { "reprint \($0)" }.joined(separator: #"\015\012"#)
        let reprint = #"%output %0 \033[?2026h\033[H\033[2J\033[3J"# + rows + #"\033[?2026l"# + "\n"
        controller.pump(Data(reprint.utf8))
        for _ in 0..<3 { await drain(controller) }
        for _ in 0..<100 where surface.isHoldingRedraw { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(surface.isHoldingRedraw, "the clear's hold never ended")
        surface.terminalDidChange()
        let scroll = surface.scrollState
        XCTAssertGreaterThanOrEqual(scroll.offset, scroll.maxRow, "the viewport stopped partway up the reprint")
        surface.rendererShowedFrame(scroll: scroll)
        XCTAssertEqual(surface.gridScroll.restRows, 12, "the reprint's frame dropped the rest in the grid")
        XCTAssertNil(surface.gridScroll.pinLiftRows, "the reprint's frame pinned the place")

        await fixture.session.shutdown()
    }

    /// A pause's recapture rewrites the history in place as a clear does: the follow limit, a row of the old history,
    /// goes with it, and the next frame at the bottom sets it again.
    func testAPauseDropsTheFollowLimitUnderARestInTheGrid() async throws {
        let (fixture, surface) = try await makeGridFixture()
        defer { fixture.window.isHidden = true }
        surface.updateGridScroll { $0.rest(atRows: 12, targetRows: 20) }
        surface.rendererShowedFrame(scroll: surface.scrollState)
        XCTAssertNotNil(surface.followLimitRow, "the rest in the grid set no follow limit")

        fixture.surface.renderer.notePanePaused()
        XCTAssertNil(surface.followLimitRow, "the pause kept the old history's follow limit")
        XCTAssertEqual(surface.gridScroll.restRows, 12, "the pause dropped the rest in the grid")

        surface.rendererShowedFrame(scroll: surface.scrollState)
        XCTAssertNotNil(surface.followLimitRow, "the frame after the pause set no follow limit")

        await fixture.session.shutdown()
    }
}
