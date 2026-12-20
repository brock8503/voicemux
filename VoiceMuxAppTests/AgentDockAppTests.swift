import UIKit
import XCTest
@testable import VoiceMux

/// The agent's bar on a terminal and on Home, and the drawer it opens (was AgentComposeButtonUITests and part of
/// AgentUITests).
@MainActor
final class AgentDockAppTests: XCTestCase {
    /// `AgentUITests`' launch argument for the SDK widget.
    private static let widgetKey = "agent.debug.useSDKWidget"

    override func tearDown() async throws {
        await MainActor.run {
            AgentAppLaunch.tearDown()
            UserDefaults.standard.removeObject(forKey: Self.widgetKey)
        }
    }

    func testTheAgentsComposeButtonKeepsItsLabelAndOpensTheAgent() {
        AgentAppLaunch.launch(script: "live-on-start")
        guard let compose = AXDriver.waitFor("agent.dock", timeout: 5) else {
            return XCTFail("no agent compose button on the terminal")
        }
        XCTAssertNotNil(AXDriver.find("terminal.composer.toggle"), "the keyboard's composer button is missing")
        AppHarness.attachScreenshot("agent-compose-button", to: self)

        XCTAssertEqual(compose.accessibilityLabel, "Ask VoiceMux")
        AgentAppLaunch.startDocked()
    }

    func testDebugWidgetLauncherAppearsWhenEnabled() {
        UserDefaults.standard.set(true, forKey: Self.widgetKey)
        AgentAppLaunch.launch(script: "live-on-start")
        XCTAssertNotNil(AXDriver.waitFor("Open agent widget", timeout: 3), "no widget launcher")
        XCTAssertNil(AXDriver.find("agent.dock"), "the agent bar shows beside the widget launcher")
    }

    func testDebugWidgetShowsSetupNoteWithoutAgentConfiguration() {
        UserDefaults.standard.set(true, forKey: Self.widgetKey)
        AppHarness.launchSeededSimulatorTerminal()
        XCTAssertNotNil(AXDriver.waitFor("Set up the agent in Settings first.", timeout: 3), "no setup note")
        XCTAssertNil(AXDriver.find("Open agent widget"), "a widget launcher shows with no agent")
    }

    /// With an agent set up, the drawer has no set-up hint.
    func testDrawerWithAnAgentHasNoSetUpHint() {
        AgentAppLaunch.launch(script: "live-on-start", opensTerminal: false)
        XCTAssertTrue(AXDriver.tap("agent.ask-bar.text"), "no Ask bar")
        XCTAssertNotNil(AXDriver.waitFor("agent.drawer", timeout: 3), "no drawer")
        XCTAssertNil(AXDriver.find("agent.setup.open"), "the drawer has a set-up hint")
    }

    /// The drawer's composer warms dictation as it appears, so the first tap on its mic doesn't load the speech
    /// model.
    func testTheDrawersComposerPreparesDictationAsItAppears() {
        AgentAppLaunch.launch(script: "echo")
        let mark = loggedEvents().last.flatMap { Int($0.split(separator: " ").first ?? "") } ?? 0

        AgentAppLaunch.startDocked()
        XCTAssertTrue(AXDriver.tap("agent.dock"))
        XCTAssertNotNil(AXDriver.waitFor("agent.drawer", timeout: 3), "no drawer")
        let prepared = AppHarness.spin(timeout: 5) {
            loggedEvents().contains { line in
                let words = line.split(separator: " ")
                return (Int(words.first ?? "") ?? 0) > mark && words.contains("prepare.requested")
                    && words.contains("from=drawer")
            }
        }
        XCTAssertTrue(prepared, "the drawer's composer didn't prepare dictation")
    }

    private func loggedEvents() -> [String] {
        AgentAppLaunch.probe("terminal.log.events")
    }
}
