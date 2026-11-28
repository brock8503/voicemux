import XCTest
@testable import VoiceMux

/// The fast twin of an agent UI test runs here: the real root model, tool router and approval coordinator, on the
/// UI tests' bundled agent script and their simulated tmux, in-process. One session, `ui-test` on
/// `UI Test Server`, as the UI tests' seeded connection has.
@MainActor
struct AgentJourney {
    let model: VoiceMuxRootModel
    let workspace: SavedWorkspace
    let control: VoiceMuxAppControl
    private let transports: () -> [ScriptedAgentTransport]

    /// What the agent's tools asked of the app, as the UI tests' `agent.debug.calls` shows.
    var controlCalls: [String] { (model.router.control as? RecordingVoiceMuxAppControl)?.calls ?? [] }

    /// The transport of the conversation that started first.
    var transport: ScriptedAgentTransport? { transports().first }

    fileprivate init(
        model: VoiceMuxRootModel, workspace: SavedWorkspace, transports: @escaping () -> [ScriptedAgentTransport]
    ) {
        self.model = model
        self.workspace = workspace
        self.control = VoiceMuxAppControl(model: model)
        self.transports = transports
    }

    /// Waits for `condition`, checking every few milliseconds, for up to `timeout`.
    func waitUntil(timeout: Duration = .seconds(2), _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return true
    }

    /// Opens the session and waits until it lists its windows, as the UI tests' launch does before the agent starts.
    func openSession(file: StaticString = #filePath, line: UInt = #line) async {
        await model.connect(to: workspace.id)
        let shown = await waitUntil {
            if case .terminal(let terminal) = control.screen { return !terminal.windows.isEmpty }
            return false
        }
        XCTAssertTrue(shown, "the session never listed its windows", file: file, line: line)
    }

    func launch(_ mode: AgentMode = .text) async {
        await model.agent.launch(mode: mode)
    }
}

extension XCTestCase {
    /// A journey on the bundled agent script `script` (VoiceMuxApp/Resources/AgentScripts), with the simulated tmux
    /// showing `windows`.
    @MainActor
    func makeAgentJourney(
        script: String,
        windows: [SimulatedTmuxServer.Window] = [.init(id: 0, index: 0, name: "window-0", panes: [0])],
        environment: [String: String] = [:]
    ) async throws -> AgentJourney {
        let server = SavedServer(displayName: "UI Test Server", host: "example.com", username: "tester")
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "ui-test")
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            transportFactory: { _, _, _ in SimulatedTmuxControlTransport(server: SimulatedTmuxServer(windows: windows)) },
            agentScript: .fixture(script),
            // The UI tests' VOICEMUX_UI_TEST_AGENT_* settings; control calls are always recorded, as the UI tests ask.
            agentTestEnvironment: ["VOICEMUX_UI_TEST_AGENT_CONTROL": "recording"].merging(environment) { $1 }
        )
        try await harness.credentialHelper.savePassword("demo-password", for: server.id)
        await harness.model.load()
        let transports = harness.agentTransports
        return AgentJourney(model: harness.model, workspace: workspace, transports: { transports.created })
    }
}
