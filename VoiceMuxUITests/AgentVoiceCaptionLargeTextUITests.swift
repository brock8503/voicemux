import XCTest

/// The voice screen at the largest text size, upright: the orb and the gaps shrink as on a phone on its side, so the
/// agent's line gets its lines. The AX XXXL sweep (2026-12-14) found it cut to 3 of its 6, under a full-size orb.
@MainActor
final class AgentVoiceCaptionLargeTextUITests: AgentUITestCase {
    func testTheCaptionGetsItsLinesAtTheLargestTextSize() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        launchWithAgentScript(
            "voice-captions", recordControl: true,
            controlReplies: ["readPane": ["pane": "%0", "text": "GET /health 200", "truncated": false]]
        )
        startVoiceFromDock()
        XCTAssertTrue(app.otherElements["agent.voice"].waitForExistence(timeout: 3), "no voice screen")
        let caption = app.staticTexts["agent.voice.caption"]
        XCTAssertTrue(caption.waitForLabel(containing: "Health checks", timeout: 4))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "voice-caption-large-text"
        shot.lifetime = .keepAlways
        add(shot)
        // Three lines of title2 at this size are about 155 pt; five or more take 250.
        XCTAssertGreaterThan(caption.frame.height, 250, "the caption is \(caption.frame)")
        // Upright, the sheet still swipes down to the drawer: the landscape-only button stays away.
        XCTAssertFalse(app.buttons["agent.voice.conversation"].exists, "Show conversation appeared upright")
        let heard = app.staticTexts["agent.voice.heard"]
        if heard.exists {
            XCTAssertLessThanOrEqual(caption.frame.maxY, heard.frame.minY, "the caption runs into the heard line")
        }
    }
}
