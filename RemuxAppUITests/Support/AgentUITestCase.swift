import XCTest

/// Base class for agent UI tests. The app replays a bundled agent script instead of reaching ElevenLabs.
class AgentUITestCase: RemuxUITestCase {
    /// Launches the app with the agent replaying the bundled script `name`.
    /// - Parameters:
    ///   - seedServer: Seeds a saved server and session.
    ///   - opensTerminal: With `seedServer`, opens the seeded session; without it, stays on Home.
    ///   - recordControl: Records the app-control calls the agent makes (used from a later task).
    ///   - highlightLingerMs: How long a highlight lingers, when the app honors it.
    ///   - autoSend: Text the scripted conversation sends once it starts.
    func launchWithAgentScript(
        _ name: String,
        seedServer: Bool = true,
        opensTerminal: Bool = true,
        recordControl: Bool = false,
        highlightLingerMs: Int? = nil,
        autoSend: String? = nil
    ) {
        app.launchEnvironment["REMUX_UI_TEST_AGENT_SCRIPT"] = name
        if let autoSend {
            app.launchEnvironment["REMUX_UI_TEST_AGENT_AUTOSEND"] = autoSend
        }
        if let highlightLingerMs {
            app.launchEnvironment["REMUX_UI_TEST_AGENT_HIGHLIGHT_LINGER_MS"] = String(highlightLingerMs)
        }
        if recordControl {
            app.launchEnvironment["REMUX_UI_TEST_AGENT_CONTROL"] = "recording"
        }

        if seedServer && opensTerminal {
            launchSeededSimulatorTerminal()
        } else if seedServer {
            app.launchEnvironment.merge(
                [
                    "REMUX_UI_TESTING": "1",
                    "REMUX_DEBUG_SEED_CONNECTION": "1",
                    "REMUX_DEBUG_SERVER_NAME": "UI Test Server",
                    "REMUX_DEBUG_SERVER_HOST": "example.com",
                    "REMUX_DEBUG_SERVER_USERNAME": "tester",
                    "REMUX_DEBUG_SERVER_PASSWORD": "password",
                    "REMUX_DEBUG_TMUX_SESSION": "ui-test",
                ],
                uniquingKeysWith: { _, new in new }
            )
            app.launch()
        } else {
            launchSimulatorApp()
        }
    }

    /// Sends `text` to the agent through the composer. Until the composer exists, pass `autoSend` to
    /// `launchWithAgentScript` instead.
    func triggerScriptedText(_ text: String) {
        let field = app.textViews["agent.composer.field"]
        guard field.waitForExistence(timeout: 2) else {
            XCTFail("agent.composer.field does not exist yet; use autoSend in launchWithAgentScript instead.")
            return
        }
        field.tap()
        field.typeText(text)
        app.buttons["agent.composer.send"].tap()
    }

    /// The scripted transport's calls so far, read from the `agent.debug.transport` probe.
    func transportLog() -> [String] {
        let probe = app.descendants(matching: .any)["agent.debug.transport"].firstMatch
        guard probe.waitForExistence(timeout: 5) else {
            XCTFail("agent.debug.transport probe is missing; launch with launchWithAgentScript.")
            return []
        }
        let value = probe.value as? String ?? ""
        return value.isEmpty ? [] : value.components(separatedBy: "\n")
    }
}
