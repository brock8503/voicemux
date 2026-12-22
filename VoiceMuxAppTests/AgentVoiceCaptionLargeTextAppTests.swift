import UIKit
import XCTest
@testable import VoiceMux

/// The voice screen at the largest text size, upright: the orb and the gaps shrink as on a phone on its side, so the
/// agent's line gets its lines. The AX XXXL sweep (2026-12-14) found it cut to 3 of its 6, under a full-size orb
/// (was AgentVoiceCaptionLargeTextUITests).
@MainActor
final class AgentVoiceCaptionLargeTextAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AgentAppLaunch.tearDown() }
    }

    func testTheCaptionGetsItsLinesAtTheLargestTextSize() {
        var options = AgentAppLaunch.Options()
        options.controlReplies = ["readPane": ["pane": "%0", "text": "GET /health 200", "truncated": false]]
        UserDefaults.standard.set(false, forKey: AgentCheckInSettingsRow.isEnabledKey)
        var environment = options.environment
        environment["VOICEMUX_UI_TEST_DOCKED_LAUNCH"] = "1"
        environment["VOICEMUX_UI_TEST_AGENT_SCRIPT"] = "voice-captions"
        environment["VOICEMUX_UI_TEST_AGENT_CONTROL"] = "recording"
        AppHarness.launchSeededSimulatorTerminal(environment, contentSize: .accessibilityExtraExtraExtraLarge)
        XCTAssertNotNil(Sched2.button("agent.dock.voice", timeout: 5))
        XCTAssertTrue(TouchDriver.tap("agent.dock.voice"))
        XCTAssertNotNil(AXDriver.waitFor("agent.voice", timeout: 3), "no voice screen")
        let said = AppHarness.spin(timeout: 4) {
            AXDriver.find("agent.voice.caption")?.accessibilityLabel?.contains("Health checks") == true
        }
        XCTAssertTrue(said, "caption: \(AXDriver.find("agent.voice.caption")?.accessibilityLabel ?? "none")")
        AppHarness.spin(timeout: 1)
        AppHarness.attachScreenshot("voice-caption-large-text", to: self)
        guard let text = AXDriver.waitForSettled("agent.voice.caption", timeout: 3) else {
            return XCTFail("the caption disappeared")
        }
        XCTAssertTrue(text.accessibilityTraits.contains(.staticText))
        let caption = text.accessibilityFrame
        // Three lines of title2 at this size are about 155 pt; five or more take 250.
        XCTAssertGreaterThan(caption.height, 250, "the caption is \(caption)")
        // Upright, the sheet still swipes down to the drawer: the landscape-only button stays away.
        XCTAssertNil(AXDriver.find("agent.voice.conversation"), "Show conversation appeared upright")
        if let heard = AXDriver.find("agent.voice.heard") {
            XCTAssertTrue(heard.accessibilityTraits.contains(.staticText))
            XCTAssertLessThanOrEqual(
                caption.maxY, heard.accessibilityFrame.minY, "the caption runs into the heard line"
            )
        }
    }
}
