import XCTest

/// A swipe up inside the drawer's transcript scrolls it. The sheet's default let a swipe on its content resize it
/// first, so a swipe up meant for the history pulled the drawer up to voice (user report, 2026-12-13).
@MainActor
final class AgentDrawerSwipeScrollsUITests: AgentUITestCase {
    func testASwipeUpInTheHistoryScrollsItAndLeavesTheDrawerWhereItIs() {
        launchWithAgentScript("review-approval-after-messages")
        openAgentDrawer()
        let drawer = app.descendants(matching: .any)["agent.drawer"].firstMatch
        let transcript = app.descendants(matching: .any)["agent.transcript"].firstMatch
        XCTAssertTrue(transcript.waitToExist(timeout: 5))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        // Back up the history first: it opens at its foot, where a swipe up has nothing left to scroll.
        transcript.swipeDown()
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        let drawerTop = drawer.frame.minY
        let line = transcript.staticTexts.element(boundBy: 0)
        XCTAssertTrue(line.exists, "the transcript shows no text")
        let lineTop = line.frame.minY

        transcript.swipeUp()
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))

        XCTAssertFalse(app.descendants(matching: .any)["agent.voice"].firstMatch.exists, "the swipe opened voice")
        XCTAssertEqual(drawer.frame.minY, drawerTop, accuracy: 2, "the swipe moved the drawer")
        XCTAssertLessThan(line.frame.minY, lineTop - 40, "the swipe didn't scroll the history")
    }
}
