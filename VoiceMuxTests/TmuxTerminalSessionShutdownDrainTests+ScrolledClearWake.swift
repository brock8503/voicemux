import XCTest
@testable import VoiceMux

extension TmuxTerminalSessionShutdownDrainTests {
    /// A clear while the active pane is scrolled up with no place kept (a drag let it go) holds no frame, and Ghostty
    /// moved the viewport to the bottom in the feed. The renderer's wake waits past main hearing of the clear, for
    /// the pane's next change on main, which puts the place back: a frame drawn between the two showed the pane's
    /// bottom for a frame.
    func testAClearUnderADragWakesTheRendererOnlyOnceThePlaceIsBack() async throws {
        let (fixture, managed, _) = try await scrolledUpFixture()
        defer { fixture.window.isHidden = true }
        let controller = try XCTUnwrap(fixture.session.controller)
        let paneID = fixture.surface.paneID
        // What a drag's start does (`GhosttyPaneScrollContainerView.scrollViewWillBeginDragging`).
        managed.releaseHeldAnchor()
        XCTAssertNil(managed.scrolledAnchor)
        controller.queue.sync { controller.holdWakes(afterClearing: [paneID]) }

        controller.callbacks.onPaneCleared(paneID, .now)
        XCTAssertFalse(managed.isHoldingRedraw, "the clear held a frame")
        XCTAssertTrue(
            controller.queue.sync { controller.clearWakeHolds.withholds(paneID) },
            "the renderer woke before the pane's change put the place back"
        )

        controller.callbacks.onActivePaneChanged(paneID)
        XCTAssertFalse(controller.queue.sync { controller.clearWakeHolds.withholds(paneID) }, "the wake still waits")

        await fixture.session.shutdown()
    }

    /// A clear that holds the frame over a kept place lets the renderer draw as soon as main has heard of it, as
    /// before: the held frame covers the reprint.
    func testAClearThatHoldsTheFrameWakesTheRendererOnceMainHearsOfIt() async throws {
        let (fixture, managed, _) = try await scrolledUpFixture()
        defer { fixture.window.isHidden = true }
        let controller = try XCTUnwrap(fixture.session.controller)
        let paneID = fixture.surface.paneID
        controller.queue.sync { controller.holdWakes(afterClearing: [paneID]) }

        controller.callbacks.onPaneCleared(paneID, .now)
        XCTAssertTrue(managed.isHoldingRedraw, "the clear held no frame")
        XCTAssertFalse(controller.queue.sync { controller.clearWakeHolds.withholds(paneID) }, "the wake still waits")

        await fixture.session.shutdown()
    }
}
