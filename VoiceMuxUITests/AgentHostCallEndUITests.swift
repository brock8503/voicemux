import XCTest

/// A host-server call still running when the agent hangs up: its card in the drawer says the conversation ended
/// instead of running for good.
final class AgentHostCallEndUITests: AgentUITestCase {
    func testAHostCallRunningAtTheHangUpShowsTheConversationEnded() {
        launchWithAgentScript("mcp-running-then-hang-up", recordControl: true, hostServerName: "mac-mini")
        openAgentDrawer()
        let run = app.buttons["agent.approval.mcp:t9.run"]
        XCTAssertTrue(run.waitForExistence(timeout: 3))
        run.tap()
        let status = app.staticTexts["agent.tool.mcp:t9.status"]
        XCTAssertTrue(status.waitForLabel(containing: "running", timeout: 3), "status: \(status.label)")

        triggerScriptedText("bye")
        XCTAssertTrue(app.staticTexts["Goodbye for now."].waitForExistence(timeout: 3))
        _ = status.waitForLabel(containing: "failed", timeout: 3)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "drawer after the hang-up"
        shot.lifetime = .keepAlways
        add(shot)

        XCTAssertTrue(status.label.contains("failed"), "the host call's card after the hang-up: \(status.label)")
        XCTAssertEqual(app.staticTexts["agent.tool.mcp:t9.failure"].label, "The conversation has ended.")
    }
}
