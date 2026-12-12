import XCTest

/// The red X beside the agent's orb ends the conversation, from the dock and from the drawer.
final class AgentStopUITests: AgentUITestCase {
    func testTheDocksXEndsTheConversation() {
        launchWithAgentScript("voice-captions", recordControl: true)
        let stop = app.buttons["agent.dock.stop"]
        XCTAssertTrue(app.buttons["agent.dock"].waitForExistence(timeout: 5))
        XCTAssertFalse(stop.exists, "the X shows before any conversation")
        startAgentDocked()
        XCTAssertTrue(stop.waitForExistence(timeout: 3), "no X beside the dock's orb")
        XCTAssertEqual(stop.label, "End conversation")

        stop.tap()

        XCTAssertTrue(app.staticTexts["agent.dock.line"].waitForLabel(containing: "ended", timeout: 3))
        XCTAssertTrue(waitForTransportLog(containing: "end", timeout: 3), "transport log: \(transportLog())")
        XCTAssertTrue(stop.waitForNonExistence(timeout: 3), "the X stayed once the conversation ended")
    }

    func testTheDrawersXEndsTheConversation() {
        launchWithAgentScript("voice-captions", recordControl: true)
        startAgentDocked()
        app.buttons["agent.dock"].tap()
        let stop = app.buttons["agent.drawer.stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 4), "no X beside the drawer's orb")

        stop.tap()

        XCTAssertTrue(waitForTransportLog(containing: "end", timeout: 3), "transport log: \(transportLog())")
        XCTAssertTrue(stop.waitForNonExistence(timeout: 3), "the X stayed once the conversation ended")
    }
}
