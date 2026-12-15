import XCTest

/// The voice screen on a phone on its side at the largest text size: its top row and controls still fit. With the
/// orb there was no room for them, and the session's breadcrumb was cut off at the top (main, 2026-12-14).
final class AgentVoiceLandscapeLargeTextUITests: AgentUITestCase {
    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    func testTheVoiceScreenFitsInLandscapeAtTheLargestTextSize() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        launchWithAgentScript(
            "voice-captions", recordControl: true,
            controlReplies: ["readPane": ["pane": "%0", "text": "GET /health 200", "truncated": false]]
        )
        XCUIDevice.shared.orientation = .landscapeLeft
        startVoiceFromDock()
        let voice = app.otherElements["agent.voice"]
        XCTAssertTrue(voice.waitToExist(timeout: 3))
        XCTAssertTrue(app.staticTexts["agent.voice.caption"].waitForLabel(containing: "Health checks", timeout: 4))
        RunLoop.current.run(until: Date().addingTimeInterval(1))

        let window = app.windows.firstMatch.frame
        let ids = [
            "agent.voice.navigation.title.session", "agent.voice.navigation", "agent.voice.mute", "agent.voice.end"
        ]
        for id in ids {
            let button = app.buttons[id]
            XCTAssertTrue(button.waitToExist(timeout: 3), "\(id) is missing")
            XCTAssertTrue(button.isHittable, "\(id) can't be tapped: \(button.frame)")
            XCTAssertGreaterThanOrEqual(button.frame.minY, max(voice.frame.minY, window.minY),
                                        "\(id) is cut off at the top: \(button.frame), sheet \(voice.frame)")
            XCTAssertLessThanOrEqual(button.frame.maxY, window.maxY, "\(id) is cut off at the bottom: \(button.frame)")
        }
        // What the agent is doing still shows, above its line.
        XCTAssertTrue(app.staticTexts["agent.voice.activity"].exists, "no activity label")
    }
}
