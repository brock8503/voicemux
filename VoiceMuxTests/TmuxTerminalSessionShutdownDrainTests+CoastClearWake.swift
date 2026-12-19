import XCTest
@testable import VoiceMux

extension TmuxTerminalSessionShutdownDrainTests {
    /// A clear under a coast holds no frame, and the scroll view tells the viewport its place again on main at once
    /// (the finger's hold, then each coast step), long before the reprint's change. Once the clearing output is fed,
    /// the renderer's wake goes at the next tell: waiting for the change stopped the coast drawing for up to the cap
    /// while it moved 2 to 3 rows.
    func testAClearUnderACoastWakesTheRendererAtTheFirstTellAfterItsFeed() async throws {
        let (fixture, managed, _) = try await scrolledUpFixture()
        defer { fixture.window.isHidden = true }
        let controller = try XCTUnwrap(fixture.session.controller)
        let paneID = fixture.surface.paneID
        // What a drag's start does (`GhosttyPaneScrollContainerView.scrollViewWillBeginDragging`).
        managed.releaseHeldAnchor()
        controller.queue.sync { controller.holdWakes(afterClearing: [paneID]) }
        controller.callbacks.onPaneCleared(paneID, .now)
        XCTAssertFalse(managed.isHoldingRedraw, "the clear held a frame")

        controller.callbacks.onPaneClearFed(paneID)
        // A coast step tells the viewport its place.
        managed.scrollToPosition(row: managed.scrollState.maxRow - 58, cellOffset: 0)
        XCTAssertFalse(
            controller.queue.sync { controller.clearWakeHolds.withholds(paneID) },
            "the wake still waits for the pane's change with its place told again"
        )

        await fixture.session.shutdown()
    }

    /// Main hears of a clear before the writer feeds it. A tell in between is undone by the feed, which moves the
    /// viewport to the bottom: drawing then would show the bottom, the flash the wait is for. Only a tell after the
    /// feed ends it.
    func testATellBeforeTheClearIsFedKeepsTheRendererWaiting() async throws {
        let (fixture, managed, _) = try await scrolledUpFixture()
        defer { fixture.window.isHidden = true }
        let controller = try XCTUnwrap(fixture.session.controller)
        let paneID = fixture.surface.paneID
        managed.releaseHeldAnchor()
        controller.queue.sync { controller.holdWakes(afterClearing: [paneID]) }
        controller.callbacks.onPaneCleared(paneID, .now)

        managed.scrollToPosition(row: managed.scrollState.maxRow - 58, cellOffset: 0)
        controller.callbacks.onPaneClearFed(paneID)
        XCTAssertTrue(
            controller.queue.sync { controller.clearWakeHolds.withholds(paneID) },
            "a tell the feed undid woke the renderer"
        )

        managed.scrollToPosition(row: managed.scrollState.maxRow - 57, cellOffset: 0)
        XCTAssertFalse(controller.queue.sync { controller.clearWakeHolds.withholds(paneID) }, "the wake still waits")

        await fixture.session.shutdown()
    }
}
