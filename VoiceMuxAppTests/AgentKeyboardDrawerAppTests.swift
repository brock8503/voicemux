import UIKit
import XCTest
@testable import VoiceMux

/// The drawer's composer holding the sheet at the drawer's height (was AgentUITests'
/// testTheKeyboardKeepsTheDrawerAtMedium).
@MainActor
final class AgentKeyboardDrawerAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AgentAppLaunch.tearDown() }
    }

    /// While the drawer's composer has the keyboard, a drag up stays at the drawer's height and never starts voice.
    func testTheKeyboardKeepsTheDrawerAtMedium() {
        AgentAppLaunch.launch(script: "live-on-start")
        XCTAssertTrue(TouchDriver.tap("agent.dock"), "no agent bar")
        XCTAssertTrue(AXDriver.waitForAbsence("agent.dock.placeholder", timeout: 3), "the conversation never started")
        XCTAssertTrue(TouchDriver.tap("agent.dock"))
        XCTAssertNotNil(AXDriver.waitFor("agent.drawer", timeout: 3), "no drawer")

        XCTAssertTrue(TouchDriver.tap("agent.composer.field"), "no composer")
        let focused = AppHarness.spin(timeout: 3) {
            AXDriver.textInput("agent.composer.field")?.isFirstResponder == true
        }
        XCTAssertTrue(focused, "the composer didn't take the keyboard")
        XCTAssertTrue(AXDriver.textInput("agent.composer.field") is UITextView, "the composer isn't a text view")

        guard let drawer = AXDriver.waitForSettled("agent.drawer", timeout: 3), let window = AppHarness.root else {
            return XCTFail("no drawer")
        }
        let top = drawer.accessibilityFrame
        TouchDriver.drag(
            from: CGPoint(x: top.midX, y: top.minY + 6), to: CGPoint(x: top.midX, y: window.bounds.height * 0.05),
            steps: 12, stepDelay: 0.01
        )

        XCTAssertNil(AXDriver.waitFor("agent.voice", timeout: 2), "a drag reached voice")
        XCTAssertNotNil(AXDriver.find("agent.drawer"), "the drawer went")
        let transport = AgentAppLaunch.probe("agent.debug.transport")
        XCTAssertFalse(transport.contains { $0.contains("start(voice)") }, "transport log: \(transport)")
    }
}
