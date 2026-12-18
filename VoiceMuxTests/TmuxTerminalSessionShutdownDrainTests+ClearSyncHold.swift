import XCTest
@testable import VoiceMux

extension TmuxTerminalSessionShutdownDrainTests {
    /// Ink clears a pane and reprints it inside one synchronized update. Main wakes the renderer itself at every move
    /// of a drag, and a wake asked for before the chunk is fed drew the cleared pane at its bottom before main heard of
    /// the clear: the update stays open, so the renderer draws nothing new, until the clear's hold ends.
    func testAClearsUpdateStaysOpenUntilMainHearsTheReprint() async throws {
        let (fixture, managed, _) = try await scrolledUpFixture()
        defer { fixture.window.isHidden = true }
        let controller = try XCTUnwrap(fixture.session.controller)
        let paneID = fixture.surface.paneID
        // What a drag's start does (`GhosttyPaneScrollContainerView.scrollViewWillBeginDragging`).
        managed.releaseHeldAnchor()
        let changes = fixture.session.activePaneChangeCount

        let update = #"%output %0 \033[?2026h\033[2J\033[3J\033[Hreprint\015\012\033[?2026l"# + "\n"
        controller.pump(Data(update.utf8))
        try await untilActivePaneChanges(after: changes, fixture)
        XCTAssertNotNil(
            controller.queue.sync { controller.renderHolds[paneID] },
            "the program's end of its update let the renderer draw before main heard of the clear"
        )

        let later = fixture.session.activePaneChangeCount
        controller.pump(Data("%output %0 more\\015\\012\n".utf8))
        try await untilActivePaneChanges(after: later, fixture)
        let clock = ContinuousClock()
        let deadline = clock.now + .milliseconds(100)
        while controller.queue.sync(execute: { controller.renderHolds[paneID] }) != nil, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertNil(controller.queue.sync { controller.renderHolds[paneID] }, "the update outlived the clear's hold")

        await fixture.session.shutdown()
    }
}
