import UIKit
import XCTest
@testable import VoiceMux

/// The red X beside the agent's orb ends the conversation, from the dock and from the drawer (was
/// AgentStopUITests).
@MainActor
final class AgentStopAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AgentAppLaunch.tearDown() }
    }

    func testTheDocksXEndsTheConversation() {
        AgentAppLaunch.launch(script: "voice-captions", recordControl: true)
        XCTAssertNotNil(AXDriver.waitFor("agent.dock", timeout: 5), "no agent bar")
        XCTAssertNil(AXDriver.find("agent.dock.stop"), "the X shows before any conversation")
        AgentAppLaunch.startDocked()
        guard let stop = AXDriver.waitFor("agent.dock.stop", timeout: 3) else {
            return XCTFail("no X beside the dock's orb")
        }
        XCTAssertEqual(stop.accessibilityLabel, "End conversation")

        XCTAssertTrue(AXDriver.tap("agent.dock.stop"))

        let ended = AppHarness.spin(timeout: 3) {
            AXDriver.find("agent.dock.line")?.accessibilityLabel?.contains("ended") == true
        }
        XCTAssertTrue(ended, "the dock's line: \(AXDriver.find("agent.dock.line")?.accessibilityLabel ?? "none")")
        XCTAssertTrue(
            AgentAppLaunch.waitForProbe("agent.debug.transport", containing: "end", timeout: 3),
            "transport log: \(AgentAppLaunch.probe("agent.debug.transport"))"
        )
        XCTAssertTrue(
            AXDriver.waitForAbsence("agent.dock.stop", timeout: 3), "the X stayed once the conversation ended"
        )
    }

    func testTheDrawersXEndsTheConversation() {
        AgentAppLaunch.launch(script: "voice-captions", recordControl: true)
        AgentAppLaunch.startDocked()
        XCTAssertTrue(AXDriver.tap("agent.dock"))
        XCTAssertNotNil(AXDriver.waitFor("agent.drawer.stop", timeout: 4), "no X beside the drawer's orb")

        XCTAssertTrue(AXDriver.tap("agent.drawer.stop"))

        XCTAssertTrue(
            AgentAppLaunch.waitForProbe("agent.debug.transport", containing: "end", timeout: 3),
            "transport log: \(AgentAppLaunch.probe("agent.debug.transport"))"
        )
        XCTAssertTrue(
            AXDriver.waitForAbsence("agent.drawer.stop", timeout: 3), "the X stayed once the conversation ended"
        )
    }
}
