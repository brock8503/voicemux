import UIKit
import XCTest
@testable import VoiceMux

/// With the agent's configuration unreadable, the voice screen says it couldn't read it, not that the agent isn't
/// set up (was AgentConfigurationUnreadableUITests' voice test; the drawer's stays there, as it types into Agent
/// Settings).
@MainActor
final class AgentConfigurationUnreadableAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testTheVoiceScreenSaysTheSettingsCouldNotBeRead() {
        var environment = AppHarness.seededServerEnvironment
        environment["VOICEMUX_UI_TEST_AGENT_CONFIG"] = "unreadable"
        AppHarness.launch(environment)
        XCTAssertTrue(AXDriver.tap("agent.ask-bar.voice"), "no orb on the Ask bar")

        guard let caption = AXDriver.waitFor("agent.voice.caption", timeout: 5) else {
            return XCTFail("the voice screen has no caption")
        }
        let label = caption.accessibilityLabel ?? ""
        XCTAssertTrue(label.hasPrefix("Couldn’t read the agent’s settings."), "the caption says: \(label)")
        for key in ["agent.voice.setup.retry", "agent.voice.setup.open"] {
            guard let button = AXDriver.find(key) else {
                XCTFail("no \(key)")
                continue
            }
            XCTAssertTrue(AXDriver.isHittable(button), "\(key) is covered")
        }
    }
}
