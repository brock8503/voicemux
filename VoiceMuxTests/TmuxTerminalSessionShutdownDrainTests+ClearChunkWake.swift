import XCTest
@testable import VoiceMux

extension TmuxTerminalSessionShutdownDrainTests {
    /// A program clears a pane the user dragged up, then reprints it in a later read, as Ink does. Main hears of the
    /// clear before its chunk is fed, and that chunk's own change reaches main right behind it: taken for the
    /// reprint's, it let the renderer draw the cleared pane at its bottom for a frame before the place came back.
    func testTheClearsOwnChangeDoesNotWakeTheRendererOfAPaneScrolledUpUnderADrag() async throws {
        let (fixture, managed, _) = try await scrolledUpFixture()
        defer { fixture.window.isHidden = true }
        let controller = try XCTUnwrap(fixture.session.controller)
        let paneID = fixture.surface.paneID
        // What a drag's start does (`GhosttyPaneScrollContainerView.scrollViewWillBeginDragging`).
        managed.releaseHeldAnchor()
        let changes = fixture.session.activePaneChangeCount

        controller.pump(Data(#"%output %0 \033[2J\033[3J\033[H"#.utf8 + Data("\n".utf8)))
        try await untilActivePaneChanges(after: changes, fixture)
        XCTAssertTrue(
            controller.queue.sync { controller.clearWakeHolds.withholds(paneID) },
            "the clear's own change woke the renderer before the reprint"
        )

        let reprinted = fixture.session.activePaneChangeCount
        controller.pump(Data("%output %0 reprint\\015\\012\n".utf8))
        try await untilActivePaneChanges(after: reprinted, fixture)
        let withheld = controller.queue.sync { controller.clearWakeHolds.withholds(paneID) }
        XCTAssertFalse(withheld, "the reprint woke nothing")

        await fixture.session.shutdown()
    }

    /// Waits, well inside the clear's 150 ms wake cap, for a change of the active pane to reach main after `count`.
    private func untilActivePaneChanges(after count: UInt64, _ fixture: NativeFixture) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .milliseconds(100)
        while fixture.session.activePaneChangeCount == count, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertNotEqual(fixture.session.activePaneChangeCount, count, "no change reached main")
    }
}
