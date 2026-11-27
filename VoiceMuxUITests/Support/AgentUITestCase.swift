import XCTest

/// Base class for agent UI tests. The app replays a bundled agent script instead of reaching ElevenLabs.
class AgentUITestCase: VoiceMuxUITestCase {
    /// Launches the app with the agent replaying the bundled script `name`.
    /// - Parameters:
    ///   - seedServer: Seeds a saved server and session.
    ///   - opensTerminal: With `seedServer`, opens the seeded session; without it, stays on Home.
    ///   - recordControl: Records the app-control calls the agent makes (read them with `recordedControlCalls()`).
    ///   - highlightLingerMs: How long a highlight lingers, when the app honors it.
    ///   - autoSend: Text the scripted conversation sends once it starts.
    ///   - controlReplies: With `recordControl`, canned answers keyed by app-control method base name
    ///     (for example `["readPane": ["pane": "%0", "text": "...", "truncated": false]]`), for calls the
    ///     simulated server can't answer.
    ///   - controlReplyDelayMs: How long each canned answer is held back.
    ///   - typeFreely: Lets the agent run act tools (new_window, run_command) without asking for approval.
    ///   - tmuxWindows: The simulated server's windows as JSON, for a server that answers what it is asked so
    ///     windows and panes can change (`SimulatedTmuxServer`), for example
    ///     `[{"id":0,"index":0,"name":"window-0","panes":[0,1]}]`. Without it the server only attaches.
    func launchWithAgentScript(
        _ name: String,
        seedServer: Bool = true,
        opensTerminal: Bool = true,
        recordControl: Bool = false,
        highlightLingerMs: Int? = nil,
        autoSend: String? = nil,
        controlReplies: [String: Any]? = nil,
        controlReplyDelayMs: Int? = nil,
        typeFreely: Bool = false,
        tmuxWindows: String? = nil,
        hostServerName: String? = nil,
        dockedLaunch: Bool = true
    ) {
        if dockedLaunch { app.launchEnvironment["VOICEMUX_UI_TEST_DOCKED_LAUNCH"] = "1" }
        if let hostServerName {
            app.launchEnvironment["VOICEMUX_UI_TEST_AGENT_HOST_SERVER_NAME"] = hostServerName
        }
        if let tmuxWindows {
            app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = tmuxWindows
        }
        if typeFreely {
            app.launchEnvironment["VOICEMUX_UI_TEST_AGENT_TYPE_FREELY"] = "1"
        }
        app.launchEnvironment["VOICEMUX_UI_TEST_AGENT_SCRIPT"] = name
        if let autoSend {
            app.launchEnvironment["VOICEMUX_UI_TEST_AGENT_AUTOSEND"] = autoSend
        }
        if let highlightLingerMs {
            app.launchEnvironment["VOICEMUX_UI_TEST_AGENT_HIGHLIGHT_LINGER_MS"] = String(highlightLingerMs)
        }
        if recordControl {
            app.launchEnvironment["VOICEMUX_UI_TEST_AGENT_CONTROL"] = "recording"
        }
        if let controlReplies,
           let data = try? JSONSerialization.data(withJSONObject: controlReplies, options: [.sortedKeys]) {
            app.launchEnvironment["VOICEMUX_UI_TEST_AGENT_CONTROL_REPLIES"] = String(decoding: data, as: UTF8.self)
        }
        if let controlReplyDelayMs {
            app.launchEnvironment["VOICEMUX_UI_TEST_AGENT_CONTROL_REPLY_DELAY_MS"] = String(controlReplyDelayMs)
        }

        if seedServer && opensTerminal {
            launchSeededSimulatorTerminal()
        } else if seedServer {
            app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
            app.launch()
        } else {
            launchSimulatorApp()
        }
    }

    /// Launches a text conversation docked (`VOICEMUX_UI_TEST_DOCKED_LAUNCH`) and expands the bar into the drawer.
    func openAgentDrawer() {
        startAgentDocked()
        app.buttons["agent.dock"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["agent.drawer"].firstMatch.waitForExistence(timeout: 3))
    }

    /// Launches a text conversation from the agent's bar, docked: these tests start it with
    /// `VOICEMUX_UI_TEST_DOCKED_LAUNCH`, where a tap would otherwise open the drawer, as Home's bar does.
    func startAgentDocked() {
        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 5))
        dock.tap()
        let live = NSPredicate { _, _ in !self.app.descendants(matching: .any)["agent.dock.placeholder"].firstMatch.exists }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: live, object: nil)], timeout: 3), .completed)
    }

    /// Starts voice mode from the agent's bar's orb.
    func startVoiceFromDock() {
        let orb = app.buttons["agent.dock.voice"]
        XCTAssertTrue(orb.waitForExistence(timeout: 5))
        orb.tap()
    }

    /// Sends `text` to the agent through the drawer's composer.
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

    /// The app-control calls the agent has made, read from the `agent.debug.calls` probe.
    func recordedControlCalls() -> [String] {
        let probe = app.descendants(matching: .any)["agent.debug.calls"].firstMatch
        guard probe.waitForExistence(timeout: 5) else {
            XCTFail("agent.debug.calls probe is missing; launch with launchWithAgentScript.")
            return []
        }
        let value = probe.value as? String ?? ""
        return value.isEmpty ? [] : value.components(separatedBy: "\n")
    }

    /// Waits until a recorded app-control call starts with `prefix`.
    func waitForRecordedControlCall(prefix: String, timeout: TimeInterval) -> Bool {
        waitForProbe("agent.debug.calls", predicate: NSPredicate(format: "value BEGINSWITH %@ OR value CONTAINS %@", prefix, "\n" + prefix), timeout: timeout)
    }

    /// Waits until the scripted transport's log contains `text`.
    func waitForTransportLog(containing text: String, timeout: TimeInterval) -> Bool {
        waitForProbe("agent.debug.transport", predicate: NSPredicate(format: "value CONTAINS %@", text), timeout: timeout)
    }

    private func waitForProbe(_ identifier: String, predicate: NSPredicate, timeout: TimeInterval) -> Bool {
        let probe = app.descendants(matching: .any)[identifier].firstMatch
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: probe)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }
}
