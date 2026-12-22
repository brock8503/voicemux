import UIKit
import XCTest
@testable import VoiceMux

/// Settings' Agent section has no Save: a field saves when it is left, and leaving Settings over a token endpoint
/// that can't be saved still asks once the section has scrolled away (was AgentSettingsAutosaveUITests' field and
/// scrolled-away tests).
@MainActor
final class AgentSettingsAutosaveAppTests: XCTestCase {
    private let badEndpoint = "http://example.com/token"

    override func setUp() async throws {
        await MainActor.run { Sched2.watchKeyboard() }
    }

    override func tearDown() async throws {
        await MainActor.run { AgentAppLaunch.tearDown() }
    }

    private func launchToSettings() {
        AgentAppLaunch.launch(script: "live-on-start", opensTerminal: false)
        Sched2.openSettingsFromHome()
    }

    private func savedShows(timeout: TimeInterval) -> Bool {
        guard let saved = AXDriver.waitFor("agent.settings.saved", timeout: timeout) else { return false }
        XCTAssertTrue(saved.accessibilityTraits.contains(.staticText), "Saved isn't text")
        return true
    }

    func testAFieldSavesWhenItIsLeft() {
        launchToSettings()
        let host = "agent.settings.host-server-name"
        Sched2.reachInSettings(host)
        XCTAssertNotNil(Sched2.textField(host))
        XCTAssertNil(AXDriver.find("agent.settings.save"), "the Agent section still has Save")
        Sched2.tapToFocus(host)
        Sched2.typeKeys("studio\n")
        XCTAssertTrue(savedShows(timeout: 5), "leaving the field didn't save it")

        Sched2.closeSettingsToHome()
        Sched2.openSettingsFromHome()
        Sched2.reachInSettings(host)
        XCTAssertEqual(Sched2.textField(host)?.text, "studio", "the host server name wasn't kept")
    }

    /// Turns Private agent on, and types the bad endpoint into its field and Return.
    private func typeTheBadEndpoint() {
        let privateAgent = "agent.settings.private"
        Sched2.reachInSettings(privateAgent)
        if Sched2.switchValue(privateAgent) != "1" {
            Sched2.flipSwitch(privateAgent)
            XCTAssertTrue(AppHarness.spin(timeout: 2) { AXDriver.find(privateAgent)?.accessibilityValue == "1" })
        }
        let endpoint = "agent.settings.token-endpoint"
        Sched2.reachInSettings(endpoint)
        XCTAssertNotNil(Sched2.textField(endpoint))
        Sched2.tapToFocus(endpoint)
        Sched2.typeKeys(badEndpoint + "\n")
        let problem = AXDriver.waitFor("Use an https:// address.", timeout: 3)
        XCTAssertNotNil(problem, "the endpoint isn't red")
        XCTAssertTrue(problem?.accessibilityTraits.contains(.staticText) ?? true, "the endpoint's problem isn't text")
    }

    /// The question isn't stale once the section scrolls away: the bad endpoint is still typed in, so leaving still
    /// asks, and it is there on the way back.
    func testLeavingAsksAfterTheSectionScrollsAway() {
        launchToSettings()
        typeTheBadEndpoint()

        let endpointShown = { AXDriver.find("agent.settings.token-endpoint").map(AXDriver.isHittable) == true }
        for _ in 0..<8 where endpointShown() { Sched2.dragSettings(upward: true) }
        XCTAssertFalse(endpointShown(), "the Agent section didn't scroll away")
        XCTAssertNotNil(Sched2.button("settings.back"), "Settings has no Back that asks")
        XCTAssertTrue(TouchDriver.tap("settings.back"))
        XCTAssertNotNil(AXDriver.alert(timeout: 3), "leaving after scrolling away didn't ask")
        XCTAssertEqual(AXDriver.waitFor("settings.keep-editing", timeout: 3)?.accessibilityLabel, "Keep Editing")
        XCTAssertTrue(Sched2.hasTrait("settings.keep-editing", .button), "Keep Editing isn't a button")
        XCTAssertTrue(AXDriver.tapAlertAction("Keep Editing"))
        Sched2.reachInSettings("agent.settings.token-endpoint")
        XCTAssertEqual(
            Sched2.textField("agent.settings.token-endpoint")?.text, badEndpoint, "the typed endpoint was lost"
        )
    }
}
