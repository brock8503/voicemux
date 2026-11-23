import XCTest

final class AgentUITests: AgentUITestCase {
    func testHarnessLaunchesScriptedAgent() {
        launchWithAgentScript("live-on-start")
        XCTAssertTrue(app.buttons["terminal.toolbar-key.0"].exists)
        XCTAssertEqual(transportLog(), [])
    }
}
