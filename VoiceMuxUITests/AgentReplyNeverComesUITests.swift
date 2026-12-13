import XCTest

/// A message the agent never answers: after the limit the dock says so, the drawer offers Try Again, and Try Again
/// sends the message again.
final class AgentReplyNeverComesUITests: AgentUITestCase {
    func testAnUnansweredMessageOffersTryAgain() {
        app.launchEnvironment["VOICEMUX_UI_TEST_REPLY_LIMIT_S"] = "3"
        launchWithAgentScript("reply-never-comes")
        openAgentDrawer()
        triggerScriptedText("status")

        let tryAgain = app.buttons["agent.drawer.tryAgain"]
        let offered = tryAgain.waitForExistence(timeout: 10)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "drawer with no answer"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertTrue(offered, "no Try Again after the limit")
        XCTAssertTrue(app.descendants(matching: .any)["agent.drawer.unanswered"].firstMatch.exists)

        tryAgain.tap()
        XCTAssertTrue(waitForTransportLog(containing: "send(status)", timeout: 3), "log: \(transportLog())")
        XCTAssertFalse(tryAgain.exists, "Try Again stayed after it was tapped")
    }
}
