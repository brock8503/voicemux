import XCTest

/// Swiping the drawer up to the voice screen's height shows the sheet's own location row (the breadcrumbs and the
/// navigation button) the first time, with or without an agent set up, as the terminal's own row fades out.
final class AgentSheetLocationRowUITests: AgentUITestCase {
    func testTheFirstSwipeUpShowsTheSheetsLocationRow() {
        launchWithAgentScript("live-on-start")
        openAgentDrawer()
        swipeTheDrawerUpAndExpectTheRow()
    }

    /// Voice coming up only after the sheet has settled at full height, as when the microphone's answer is slow
    /// on a phone: the row still shows, though the sheet doesn't move again.
    func testTheRowShowsWhenVoiceComesUpAfterTheSheetSettles() {
        app.launchEnvironment["VOICEMUX_UI_TEST_MIC_PERMISSION_DELAY_MS"] = "2500"
        launchWithAgentScript("live-on-start")
        openAgentDrawer()
        swipeTheDrawerUpAndExpectTheRow(voiceTimeout: 8)
    }

    /// The user's case: no agent, so the drawer comes up with the set-up hint and voice can't start.
    func testTheFirstSwipeUpShowsTheRowWithoutAnAgent() {
        launchSeededSimulatorTerminal()
        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 5))
        dock.tap()
        XCTAssertTrue(app.descendants(matching: .any)["agent.drawer"].firstMatch.waitForExistence(timeout: 3))
        swipeTheDrawerUpAndExpectTheRow()
    }

    private func swipeTheDrawerUpAndExpectTheRow(voiceTimeout: TimeInterval = 4) {
        let drawer = app.descendants(matching: .any)["agent.drawer"].firstMatch
        drawer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 6))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)))
        XCTAssertTrue(app.otherElements["agent.voice"].waitForExistence(timeout: voiceTimeout), "the swipe didn't reach voice")
        RunLoop.current.run(until: Date().addingTimeInterval(1))

        for id in ["agent.voice.navigation.title.session", "agent.voice.navigation"] {
            let button = app.buttons[id]
            XCTAssertTrue(button.waitForExistence(timeout: 3), "\(id) isn't on the voice screen after the first swipe up")
            XCTAssertTrue(button.isHittable, "\(id) can't be tapped: \(button.frame)")
        }
    }
}
