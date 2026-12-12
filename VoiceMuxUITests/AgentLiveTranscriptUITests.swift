import XCTest

/// Text in the agent's drawer as it is spoken.
final class AgentLiveTranscriptUITests: AgentUITestCase {
    private func bubbles(_ prefix: String) -> XCUIElementQuery {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "agent.bubble.\(prefix)"))
    }

    /// The user's line grows in one bubble as the words are transcribed, and the final words land in that bubble.
    func testTheUsersSpokenLineGrowsInPlace() {
        launchWithAgentScript("live-user-line")
        openAgentDrawer()
        triggerScriptedText("go")

        let line = bubbles("user-line").firstMatch
        XCTAssertTrue(line.waitForLabel(containing: "restart", timeout: 3), line.debugDescription)
        let identifier = line.identifier
        let top = line.frame.minY
        let grown = app.descendants(matching: .any)[identifier]
        XCTAssertTrue(grown.waitForLabel(containing: "restart the server", timeout: 3), grown.debugDescription)
        let settled = grown.waitForLabel(containing: "restart the server and check it", timeout: 3)
        XCTAssertTrue(settled, grown.debugDescription)
        XCTAssertEqual(bubbles("user-line").count, 1)
        XCTAssertEqual(bubbles("script-user").count, 0)
        XCTAssertEqual(grown.frame.minY, top, accuracy: 30, "the line moved as it grew")
    }
}
