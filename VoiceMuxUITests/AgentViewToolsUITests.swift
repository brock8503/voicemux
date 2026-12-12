import XCTest

/// The agent moves itself between the half drawer and the dock pill, and ends the conversation after its goodbye
/// (`set_agent_view`, `end_conversation`), on the `view-tools-on-start` script.
final class AgentViewToolsUITests: AgentUITestCase {
    func testTheAgentMovesItselfThenEnds() {
        launchWithAgentScript("view-tools-on-start", recordControl: true)
        startAgentDocked()
        let drawerStop = app.buttons["agent.drawer.stop"]
        let dockStop = app.buttons["agent.dock.stop"]

        XCTAssertTrue(drawerStop.waitForExistence(timeout: 8), "the agent didn't open the half drawer")
        XCTAssertTrue(drawerStop.waitForNonExistence(timeout: 8), "the agent didn't go back to the pill")
        XCTAssertTrue(dockStop.waitForExistence(timeout: 3), "no pill once the drawer went")

        let line = app.staticTexts["agent.dock.line"]
        XCTAssertTrue(line.waitForLabel(containing: "ended", timeout: 10), "line: \(line.label)")
        XCTAssertTrue(waitForTransportLog(containing: "end", timeout: 3), "transport log: \(transportLog())")
    }
}
