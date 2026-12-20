import UIKit
import XCTest
@testable import VoiceMux

/// The agent UI tests' launch (`AgentUITestCase.launchWithAgentScript`) in process: the agent replays a bundled
/// script instead of reaching ElevenLabs, and its debug probes report what it did.
@MainActor
enum AgentAppLaunch {
    /// The check-in setting's key, `AgentCheckInSettingsRow.isEnabledKey`: off, as the UI tests launch with it.
    private static let checkInKey = AgentCheckInSettingsRow.isEnabledKey

    /// Launches with the agent replaying `script`, docked (`VOICEMUX_UI_TEST_DOCKED_LAUNCH`), on the seeded
    /// server's terminal unless `opensTerminal` is false (then on Home).
    static func launch(
        script: String,
        recordControl: Bool = false,
        opensTerminal: Bool = true,
        options: Options = Options(),
        environment extra: [String: String] = [:]
    ) {
        UserDefaults.standard.set(false, forKey: checkInKey)
        var environment = [
            "VOICEMUX_UI_TEST_DOCKED_LAUNCH": "1",
            "VOICEMUX_UI_TEST_AGENT_SCRIPT": script
        ]
        if recordControl { environment["VOICEMUX_UI_TEST_AGENT_CONTROL"] = "recording" }
        environment.merge(options.environment) { _, new in new }
        environment.merge(extra) { _, new in new }
        if opensTerminal {
            AppHarness.launchSeededSimulatorTerminal(environment)
        } else {
            AppHarness.launch(AppHarness.seededServerEnvironment.merging(environment) { _, new in new })
        }
    }

    /// `launchWithAgentScript`'s other parameters, as the same launch environment.
    struct Options {
        var highlightLingerMs: Int?
        var autoSend: String?
        var controlReplies: [String: Any]?
        var controlReplyDelayMs: Int?
        var typeFreely = false
        var tmuxWindows: String?

        var environment: [String: String] {
            var result: [String: String] = [:]
            if let highlightLingerMs {
                result["VOICEMUX_UI_TEST_AGENT_HIGHLIGHT_LINGER_MS"] = String(highlightLingerMs)
            }
            if let autoSend { result["VOICEMUX_UI_TEST_AGENT_AUTOSEND"] = autoSend }
            if let controlReplies,
               let data = try? JSONSerialization.data(withJSONObject: controlReplies, options: [.sortedKeys]),
               let json = String(bytes: data, encoding: .utf8) {
                result["VOICEMUX_UI_TEST_AGENT_CONTROL_REPLIES"] = json
            }
            if let controlReplyDelayMs {
                result["VOICEMUX_UI_TEST_AGENT_CONTROL_REPLY_DELAY_MS"] = String(controlReplyDelayMs)
            }
            if typeFreely { result["VOICEMUX_UI_TEST_AGENT_TYPE_FREELY"] = "1" }
            if let tmuxWindows { result["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = tmuxWindows }
            return result
        }
    }

    static func tearDown() {
        AppHarness.tearDown()
        UserDefaults.standard.removeObject(forKey: checkInKey)
    }

    /// Starts a text conversation from the agent's bar, docked, and waits for it to go live.
    static func startDocked() {
        XCTAssertTrue(AXDriver.tap("agent.dock"), "no agent bar")
        XCTAssertTrue(AXDriver.waitForAbsence("agent.dock.placeholder", timeout: 3), "the conversation never started")
    }

    /// Starts docked and expands the bar into the drawer.
    static func openDrawer() {
        startDocked()
        XCTAssertTrue(AXDriver.tap("agent.dock"))
        XCTAssertNotNil(AXDriver.waitFor("agent.drawer", timeout: 3), "no drawer")
    }

    /// The lines of debug probe `identifier` (`agent.debug.transport`, `agent.debug.calls`).
    static func probe(_ identifier: String) -> [String] {
        let value = AXDriver.find(identifier)?.accessibilityValue ?? ""
        return value.isEmpty ? [] : value.components(separatedBy: "\n")
    }

    static func waitForProbe(_ identifier: String, containing text: String, timeout: TimeInterval) -> Bool {
        AppHarness.spin(timeout: timeout) { probe(identifier).contains { $0.contains(text) } }
    }
}
