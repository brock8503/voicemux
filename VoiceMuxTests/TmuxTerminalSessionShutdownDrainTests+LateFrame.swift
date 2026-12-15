import XCTest

@testable import VoiceMux

/// A frame main hears of late, after Ghostty has drawn newer ones (testARestInTheGridKeepsItsPlaceThroughTheBurstAfter
/// AStall, train111 on mw2638): a pin had gone back, a few rows came, and a burst carried Ghostty's viewport to the
/// follow limit at the place before main read either. The late frame's rows then moved the rest and pinned it from
/// that frame's bottom and main's stale state, which put Ghostty's viewport rows past the place it had stopped at:
/// the frame drawn at the limit showed for a frame under the pin's lift, 38 rows too new, then the pinned one.
extension TmuxTerminalSessionShutdownDrainTests {
    func testAFrameHeardOfAfterABurstStoppedTheViewportAtThePlaceLeavesItThere() async throws {
        let (fixture, surface) = try await makeGridFixture()
        defer { fixture.window.isHidden = true }
        let saved = GhosttyManagedSurface.pinIdleReturn
        defer { GhosttyManagedSurface.pinIdleReturn = saved }
        try await pinWithOutput(fixture, surface)
        let place = try XCTUnwrap(surface.gridScroll.pinPlaceRow(pinnedRow: surface.scrollState.offset))
        GhosttyManagedSurface.pinIdleReturn = 0
        surface.returnPinIfIdle()
        XCTAssertTrue(surface.rendererShowedFrame(scroll: surface.scrollState), "the bottom's frame didn't show")
        XCTAssertNotNil(surface.gridScroll.restRows, "the pin's return left no rest")

        // A few rows: Ghostty follows its bottom, and draws a frame there that main hears of only later.
        try await pumpLines(fixture, surface, 3)
        let late = surface.scrollState
        XCTAssertEqual(late.offset, late.maxRow)
        // A burst past the place, which main hasn't read: Ghostty stops its viewport at the place.
        let output = (1...30).map { "%output %0 after \($0)\\015\\012\n" }.joined()
        fixture.session.controller.pump(Data(output.utf8))
        for _ in 0..<3 { await drain(fixture.session.controller) }
        let live = surface.controlSurface.interactionState().scrollState
        XCTAssertEqual(live.offset, place, "Ghostty's viewport didn't stop at the place: \(live), late \(late)")
        XCTAssertNotEqual(surface.scrollState.maxRow, live.maxRow, "main read the burst already")

        surface.rendererShowedFrame(scroll: late)
        surface.terminalDidChange()
        XCTAssertEqual(surface.scrollState.offset, place, "the late frame moved Ghostty's viewport off the place: "
            + "\(surface.scrollState), lift \(String(describing: surface.gridScroll.pinLiftRows))")
        await fixture.session.shutdown()
    }
}
