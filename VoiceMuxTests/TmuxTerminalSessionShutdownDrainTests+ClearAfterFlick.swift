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
}
