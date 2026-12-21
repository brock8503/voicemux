import UIKit
import XCTest
@testable import VoiceMux

/// Settings' Agent section: its fields, and a private agent's behind their switch (was AgentSettingsUITests).
@MainActor
final class AgentSettingsFieldsAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testAgentSettingsFieldsExist() {
        AgentAppLaunch.launch(script: "live-on-start", opensTerminal: false)
        XCTAssertNotNil(AXDriver.waitForSettled("library.settings", timeout: 5), "no Settings button")
        XCTAssertTrue(TouchDriver.tap("library.settings"))
        XCTAssertNotNil(AXDriver.waitFor("settings.form", timeout: 5), "Settings didn't open")

        // The Agent section runs past the bottom of the screen, and the form makes its rows only near it.
        assertPlainTextField(reach("agent.settings.agent-id"), "the agent ID")
        // A private agent's fields show only with its switch on.
        guard let privateAgent = reach("agent.settings.private") else { return XCTFail("no Private agent switch") }
        XCTAssertNil(AXDriver.find("agent.settings.token-endpoint"), "the token endpoint shows for a public agent")
        XCTAssertEqual(privateAgent.accessibilityValue, "0", "the agent starts public")

        // A finger at the switch's end: a tap on its label row lands on the note.
        AppHarness.waitForTransitions()
        let frame = privateAgent.accessibilityFrame
        TouchDriver.tap(at: CGPoint(x: frame.minX + frame.width * 0.93, y: frame.midY))
        let turnedOn = AppHarness.spin(timeout: 2) {
            AXDriver.find("agent.settings.private")?.accessibilityValue == "1"
        }
        XCTAssertTrue(turnedOn, "a tap at the switch didn't turn it on")
        assertPlainTextField(reach("agent.settings.token-endpoint"), "the token endpoint")
        let secret = reach("agent.settings.app-secret") as? UITextField
        XCTAssertEqual(secret?.isSecureTextEntry, true, "the app secret isn't a secure text field")
        let voice = reach("agent.settings.voice")?.accessibilityValue
        XCTAssertTrue(["0", "1"].contains(voice), "Voice isn't a switch: its value is \(String(describing: voice))")
    }

    /// The field XCUITest's `textFields` finds: a text field, not a secure one.
    private func assertPlainTextField(_ element: NSObject?, _ name: String, line: UInt = #line) {
        guard let field = element as? UITextField else {
            return XCTFail("\(name) isn't a text field: \(String(describing: element))", line: line)
        }
        XCTAssertFalse(field.isSecureTextEntry, "\(name) is a secure field", line: line)
    }

    /// `key`'s element once the form has made it, scrolled whole on screen and hittable, as XCUITest's
    /// `isHittable` asks; nil (with a failure) otherwise.
    private func reach(_ key: String) -> NSObject? {
        guard let element = AXDriver.scroll("settings.form", untilFinds: key) else { return nil }
        AXDriver.scrollToVisible(element)
        guard let settled = AXDriver.waitForSettled(key, timeout: 2) else { return nil }
        XCTAssertTrue(AXDriver.isHittable(settled), "\(key) isn't hittable")
        return settled
    }
}
