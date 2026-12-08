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
    private let allTransports: () -> [ScriptedAgentTransport]

    /// What the agent's tools asked of the app, as the UI tests' `agent.debug.calls` shows.
    var controlCalls: [String] { (model.router.control as? RecordingVoiceMuxAppControl)?.calls ?? [] }

    /// What the dock reads now, as `AgentDockView` computes it (`agent.dock.caption`, `agent.dock.line`).
    var dock: AgentDockSummary {
        AgentDockSummary.make(
            phase: model.agent.phase, activity: model.agent.activity, transcript: model.agent.transcript,
            approvals: model.approvalCoordinator.dockApprovals
        )
    }

    /// The approval card for call `id` (`agent.approval.<id>`), as `AgentApprovalCardView` draws it.
    func card(_ id: String) -> AgentApprovalCardStore.Content? { model.approvalCards.content(for: id) }

    /// The status the tool card for call `id` shows (`agent.tool.<id>.status`).
    func toolStatus(_ id: String) -> String? { model.agent.toolRecord(id).map { AgentToolCardModel($0).statusLabel } }

    /// Whether anything in the terminal is outlined (`agent.highlight`).
    var isHighlighting: Bool { !model.agentHighlights.highlights.isEmpty }

    /// The transport of the conversation that started first.
    var transport: ScriptedAgentTransport? { transports.first }

    fileprivate init(
        model: VoiceMuxRootModel, workspace: SavedWorkspace, transports: @escaping () -> [ScriptedAgentTransport]
    ) {
        self.model = model
        self.workspace = workspace
        self.control = VoiceMuxAppControl(model: model)
        self.allTransports = transports
    }

    /// Each conversation's transport, in the order they started.
    var transports: [ScriptedAgentTransport] { allTransports() }

    /// Waits for `condition`, checking every few milliseconds, for up to `timeout`.
    /// Polls `condition` until it holds or `timeout` passes. The cap is generous: a busy runner can take seconds,
    /// and a cap only costs time when the condition never holds.
    func waitUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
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
        // Attaching to the simulated tmux on a loaded runner has taken over 2 seconds.
        let shown = await waitUntil(timeout: .seconds(10)) {
            if case .terminal(let terminal) = control.screen { return !terminal.windows.isEmpty }
            return false
        }
        XCTAssertTrue(shown, "the session never listed its windows", file: file, line: line)
    }

    /// Launches the agent and waits for its script's live, which comes through the transport's events task a moment
    /// later: text sent before then is kept unsent, so the script never answers it.
    func launch(
        _ mode: AgentMode = .text, presentation: AgentPresentation? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        await model.agent.launch(mode: mode, presentation: presentation)
        let live = await agentWaitUntil { model.agent.phase == .live }
        XCTAssertTrue(live, "\(model.agent.phase)", file: file, line: line)
    }
}

extension XCTestCase {
    /// A journey on the bundled agent script `script` (VoiceMuxApp/Resources/AgentScripts). Its session attaches as
    /// the UI tests' seeded one does (`uiTestingTmuxTranscript`), or to the simulated tmux showing `windows`, as a UI
    /// test with `VOICEMUX_UI_TEST_TMUX_WINDOWS` does. `hostServerName` is Settings' host server name.
    @MainActor
    func makeAgentJourney(
        script: String,
        windows: [SimulatedTmuxServer.Window]? = nil,
        environment: [String: String] = [:],
        controlReplies: [String: Any]? = nil,
        hostServerName: String? = nil,
        extraSessions: [String] = [],
        microphoneGranted: Bool = true,
        seedsServer: Bool = true,
        losesPasswordAfterDiscovery: Bool = false
    ) async throws -> AgentJourney {
        var environment = environment
        if let controlReplies {
            let data = try JSONSerialization.data(withJSONObject: controlReplies)
            environment["VOICEMUX_UI_TEST_AGENT_CONTROL_REPLIES"] = String(decoding: data, as: UTF8.self)
        }
        let server = SavedServer(displayName: "UI Test Server", host: "example.com", username: "tester")
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "ui-test")
        let lostPassword = LostPassword()
        let harness = makeRootModelHarness(
            servers: seedsServer ? [server] : [],
            workspaces: seedsServer ? [workspace] : [],
            transportFactory: { target, _, _ in
                guard let windows else {
                    return DeterministicTmuxControlTransport(chunks: [VoiceMuxAppDependencies.uiTestingTmuxTranscript()])
                }
                var server = SimulatedTmuxServer(windows: windows)
                server.sessionName = target.workspace.sessionName
                return SimulatedTmuxControlTransport(server: server)
            },
            // The server lists the seeded session and any extra ones, as VOICEMUX_UI_TEST_EXTRA_TMUX_SESSIONS adds.
            tmuxSessionDiscoverer: { _, _, _ in
                // As VOICEMUX_UI_TEST_CREDENTIAL_LOST_AFTER_DISCOVERY: the session lists, then its password is gone.
                if losesPasswordAfterDiscovery { await lostPassword.lose() }
                return ["ui-test"] + extraSessions
            },
            agentConfiguration: AgentConfiguration(
                agentID: "test-agent", tokenEndpoint: nil, voiceEnabled: true, hostServerName: hostServerName
            ),
            agentScript: .fixture(script),
            // The UI tests' VOICEMUX_UI_TEST_AGENT_* settings. Control calls are recorded, as the UI tests ask; the
            // recorder writes them down only while an agent script is named.
            // Outlines linger 50 ms, not a second, so a journey that waits for one to go doesn't wait long.
            agentTestEnvironment: [
                "VOICEMUX_UI_TEST_AGENT_CONTROL": "recording", "VOICEMUX_UI_TEST_AGENT_SCRIPT": script,
                AgentHighlightModel.lingerEnvironmentKey: "50",
            ].merging(environment) { $1 },
            agentMicrophonePermission: FixedAgentMicrophonePermission(granted: microphoneGranted)
        )
        if seedsServer { try await harness.credentialHelper.savePassword("demo-password", for: server.id) }
        let credentials = harness.credentialHelper
        await lostPassword.set { try? await credentials.deletePassword(for: server.id) }
        await harness.model.load()
        let transports = harness.agentTransports
        return AgentJourney(model: harness.model, workspace: workspace, transports: { transports.created })
    }
}

/// Deletes the seeded server's password when asked, once the journey has its credential store.
private actor LostPassword {
    private var delete: (@Sendable () async -> Void)?

    func set(_ delete: @escaping @Sendable () async -> Void) { self.delete = delete }
    func lose() async { await delete?() }
}
