import UIKit
import XCTest
@testable import VoiceMux

/// With the agent's configuration unreadable, the drawer says it couldn't read it, not that the agent isn't set
/// up, and Agent Settings says so too and won't save fields that never loaded (was
/// AgentConfigurationUnreadableUITests).
@MainActor
final class AgentUnreadableDrawerAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testTheDrawerAndAgentSettingsSayTheSettingsCouldNotBeRead() {
        Sched2.watchKeyboard()
        var environment = AppHarness.seededServerEnvironment
        environment["VOICEMUX_UI_TEST_AGENT_CONFIG"] = "unreadable"
        AppHarness.launch(environment)
        XCTAssertNotNil(Sched2.button("agent.ask-bar.text", timeout: 5), "no text bar on the Ask bar")
        XCTAssertTrue(TouchDriver.tap("agent.ask-bar.text"))

        guard let title = AXDriver.waitFor("agent.setup.title", timeout: 3) else {
            return XCTFail("the drawer has no notice")
        }
        XCTAssertTrue(title.accessibilityTraits.contains(.staticText), "the notice's title isn't text")
        XCTAssertEqual(title.accessibilityLabel, "Couldn’t read the agent’s settings")
        guard let retry = AXDriver.waitForSettled("agent.setup.retry", timeout: 3) else {
            return XCTFail("no Try Again")
        }
        XCTAssertTrue(Sched2.isButton(retry), "Try Again isn't a button")
        XCTAssertTrue(AXDriver.isHittable(retry), "no Try Again")
        XCTAssertTrue(TouchDriver.tap("agent.setup.retry"))
        AppHarness.spin(timeout: 0.5)
        guard let notice = AXDriver.find("agent.setup.title") else {
            return XCTFail("a read that still fails lost the notice")
        }
        XCTAssertTrue(notice.accessibilityTraits.contains(.staticText))
        XCTAssertEqual(notice.accessibilityLabel, "Couldn’t read the agent’s settings")

        XCTAssertNotNil(Sched2.button("agent.setup.open"), "no Agent Settings")
        XCTAssertTrue(TouchDriver.tap("agent.setup.open"))
        XCTAssertNotNil(
            AXDriver.waitFor("agent.settings.unreadable", timeout: 5),
            "Agent Settings doesn't say the settings couldn't be read"
        )
        XCTAssertTrue(AppHarness.waitForTransitions())
        Sched2.reachInSettings("agent.settings.agent-id")
        guard let field = Sched2.textField("agent.settings.agent-id") else { return }
        XCTAssertNil(AXDriver.find("agent.settings.save"), "the Agent section still has Save")
        Sched2.tapToFocus("agent.settings.agent-id")
        Sched2.typeKeys("x\n")
        XCTAssertEqual(field.text, "x", "the Agent ID didn't take the typing")
        XCTAssertTrue(AppHarness.spin(timeout: 2) { !field.isFirstResponder }, "Return didn't leave the field")
        let saved = AppHarness.spin(timeout: 2) { AXDriver.find("agent.settings.saved") != nil }
        XCTAssertFalse(saved, "a field left saved over settings it never read")
    }
}
