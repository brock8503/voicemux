import UIKit
import XCTest
@testable import VoiceMux

/// Settings' Agent Prompt row without an ElevenLabs key: it says so and doesn't open (was
/// ElevenLabsPromptEditorUITests' testWithoutAKeyTheRowSaysSo).
@MainActor
final class ElevenLabsPromptRowAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AgentAppLaunch.tearDown() }
    }

    func testWithoutAKeyTheRowSaysSo() {
        AgentAppLaunch.launch(script: "echo", opensTerminal: false)
        XCTAssertNotNil(AXDriver.waitForSettled("library.settings", timeout: 20), "no Settings button")
        XCTAssertTrue(TouchDriver.tap("library.settings"))
        XCTAssertNotNil(AXDriver.waitFor("settings.form", timeout: 20), "Settings didn't open")

        // The section shows the key field once it has looked for a key: the rows below it have moved by then.
        XCTAssertNotNil(AXDriver.scroll("settings.form", untilFinds: "elevenlabs.settings.key"), "no key field")
        guard let row = reach("elevenlabs.settings.prompt") else { return XCTFail("no Agent Prompt row") }
        XCTAssertTrue(row.accessibilityTraits.contains(.button), "the row isn't a button: \(row.accessibilityTraits)")
        XCTAssertFalse(AXDriver.isEnabled(row), "the row opens without a key")
        let label = row.accessibilityLabel ?? ""
        XCTAssertTrue(label.contains("Needs a key"), "the row says: \(label)")

        // A finger on it opens nothing: Settings stays, the row still under the finger.
        let frame = row.accessibilityFrame
        TouchDriver.tap(at: CGPoint(x: frame.midX, y: frame.midY))
        AppHarness.spin(timeout: 1)
        AppHarness.waitForTransitions()
        let after = AXDriver.find("elevenlabs.settings.prompt")
        XCTAssertEqual(after?.accessibilityFrame, frame, "a touch on the row left Settings")
        XCTAssertTrue(after.map(AXDriver.isHittable) == true, "a touch on the row covered Settings")
    }

    /// `key`'s element once the form has made it, scrolled whole on screen and hittable, as XCUITest's
    /// `isHittable` asks; nil otherwise.
    private func reach(_ key: String) -> NSObject? {
        guard let element = AXDriver.scroll("settings.form", untilFinds: key) else { return nil }
        AXDriver.scrollToVisible(element)
        guard let settled = AXDriver.waitForSettled(key, timeout: 2) else { return nil }
        XCTAssertTrue(AXDriver.isHittable(settled), "\(key) isn't hittable")
        return settled
    }
}
