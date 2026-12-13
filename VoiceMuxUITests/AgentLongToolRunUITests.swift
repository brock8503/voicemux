import XCTest

/// A long run of tool steps in the drawer (25 reads, each with a line from the agent): every card finishes, and the
/// drawer keeps the latest line in view. The screenshot shows the cards scrolled up under the X and the orb.
final class AgentLongToolRunUITests: AgentUITestCase {
    func testTwentyFiveToolStepsFinishAndTheDrawerFollowsTheLatest() {
        launchWithAgentScript(
            "long-tool-run",
            recordControl: true,
            controlReplies: ["readPane": ["pane": "%0", "text": "$ make test\nok", "truncated": false]]
        )
        openAgentDrawer()
        triggerScriptedText("go")
        let last = app.staticTexts["All 25 steps are done."]
        XCTAssertTrue(last.waitForExistence(timeout: 30), "the run never finished")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "drawer after 25 steps"
        shot.lifetime = .keepAlways
        add(shot)

        XCTAssertTrue(last.isHittable, "the drawer didn't follow the run to its last line")
        XCTAssertTrue(app.staticTexts["agent.tool.s25.status"].waitForLabel(containing: "done", timeout: 3))
        let readPanes = recordedControlCalls().filter { $0.hasPrefix("readPane(") }
        XCTAssertEqual(readPanes.count, 25, "calls: \(readPanes)")
    }
}
