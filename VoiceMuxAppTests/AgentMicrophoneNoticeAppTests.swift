import UIKit
import XCTest
@testable import VoiceMux

/// The microphone notice on the voice screen when the microphone is denied, in both themes: its words, a way to
/// Settings, and a dismiss that keeps it gone (was NoticeUITests' microphone test).
@MainActor
final class AgentMicrophoneNoticeAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AgentAppLaunch.tearDown() }
    }

    func testADismissedMicrophoneNoticeStaysGone() {
        for theme in ["dracula", "voicemuxLight"] {
            AgentAppLaunch.tearDown()
            AgentAppLaunch.launch(script: "live-on-start", environment: [
                "VOICEMUX_UI_TEST_THEME": theme, "VOICEMUX_UI_TEST_MIC_PERMISSION": "denied"
            ])
            XCTAssertTrue(AXDriver.tap("agent.dock.voice"), "no voice button (\(theme))")

            guard let title = AXDriver.waitFor("agent.audio.banner.title", timeout: 5) else {
                XCTFail("no microphone notice (\(theme))")
                continue
            }
            XCTAssertEqual(title.accessibilityLabel, "VoiceMux can’t use the microphone")
            XCTAssertNotNil(AXDriver.find("agent.audio.banner.settings"), "no way to Settings (\(theme))")
            AppHarness.attachScreenshot("microphone-denied-\(theme)", to: self)

            XCTAssertTrue(AXDriver.tap("agent.audio.banner.dismiss"), "no dismiss (\(theme))")
            XCTAssertTrue(AXDriver.waitForAbsence("agent.audio.banner.title", timeout: 3), "the notice didn't go")
            let cameBack = AppHarness.spin(timeout: 1) { AXDriver.find("agent.audio.banner.title") != nil }
            XCTAssertFalse(cameBack, "the notice came back (\(theme))")
        }
    }
}
