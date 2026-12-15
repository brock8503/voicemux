import XCTest

/// The voice screen on a phone on its side at the largest text size: the agent's line keeps its lines. What it heard
/// ("You: ...") kept its line there and cut the agent's to one (flex's pass over train118, 2026-12-14); now the
/// heard line goes when both don't fit.
final class AgentVoiceSideCaptionUITests: AgentUITestCase {
    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    func testTheAgentsLineKeepsItsLinesOnItsSideAtTheLargestTextSize() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        launchWithAgentScript(
            "voice-captions", recordControl: true,
            controlReplies: ["readPane": ["pane": "%0", "text": "GET /health 200", "truncated": false]]
        )
        XCUIDevice.shared.orientation = .landscapeLeft
        startVoiceFromDock()
        XCTAssertTrue(app.otherElements["agent.voice"].waitToExist(timeout: 3))
        let caption = app.staticTexts["agent.voice.caption"]
        XCTAssertTrue(caption.waitForLabel(containing: "Health checks", timeout: 4))
        RunLoop.current.run(until: Date().addingTimeInterval(1))

        // Heights across the screen; the frames may come in the upright axes on its side, so take the short side.
        let activity = app.staticTexts["agent.voice.activity"].frame
        let activityLine = min(activity.width, activity.height)
        let captionHeight = min(caption.frame.width, caption.frame.height)
        let heard = app.staticTexts["agent.voice.heard"]
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "voice-side-AXXXL"
        shot.lifetime = .keepAlways
        add(shot)
        // One line of the caption is under 2.5 activity lines; the agent's three-line reply is well over it.
        XCTAssertGreaterThan(
            captionHeight, activityLine * 2.5,
            "the agent's line is cut short: caption \(caption.frame), activity \(activity), heard shown \(heard.exists)"
        )
    }
}
