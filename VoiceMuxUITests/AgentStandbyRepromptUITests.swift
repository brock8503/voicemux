import XCTest

/// The user's 2026-12-16 report: the hosted agent asks "Are you still there?" every so often, and those lines used
/// to restart the 45 s quiet, so a silent call never stood by. Here the agent asks every 14 s after the user's last
/// word, and the call still stands by about 45 s after that word, not 45 s after the agent's last question (87 s).
final class AgentStandbyRepromptUITests: AgentUITestCase {
    func testAQuietCallStandsByThoughTheAgentKeepsAskingIfYoureThere() {
        launchWithAgentScript("voice-reprompts", recordControl: true, checksInAfterSilence: true)
        startVoiceFromDock()
        XCTAssertTrue(app.otherElements["agent.voice"].waitToExist(timeout: 5))
        XCTAssertTrue(waitForTransportLog(containing: "start(voice)", timeout: 5), "transport log: \(transportLog())")

        // Standby is due about 45 s after the user's last word; at 87 s, as before the fix, this times out.
        let line = app.staticTexts["agent.dock.line"]
        let standby = "Standing by. Next check-in in 2 min"
        XCTAssertTrue(line.waitForLabel(containing: standby, timeout: 56), "standby line: \(line.label)")
        XCTAssertTrue(waitForTransportLog(containing: "end", timeout: 5), "transport log: \(transportLog())")
        XCTAssertFalse(app.otherElements["agent.voice"].exists, "the voice screen stayed up")

        let stop = app.buttons.matching(identifier: "agent.dock.stop.standby").firstMatch
        XCTAssertTrue(stop.waitToExist(timeout: 3), "no Stop in standby")
        stop.tap()
    }
}
