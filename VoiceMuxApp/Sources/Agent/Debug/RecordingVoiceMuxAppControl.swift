#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

/// Wraps an app control, writes each call down in `FakeVoiceMuxAppControl`'s format, then forwards it. UI tests
/// read the calls from the `agent.debug.calls` probe.
///
/// Test only. The calls are recorded raw: typed text, commands and pane names go in unredacted, so this never
/// runs outside a UI test. It records only while the debug probe is active (a UI test replays an agent
/// script); otherwise it just forwards.
///
/// `VOICEMUX_UI_TEST_AGENT_CONTROL_REPLIES` holds canned answers as a JSON object keyed by method base name, for
/// calls the simulated server can't answer; a call with one is recorded but not forwarded. `readPane` and
/// `runCommand` take one as `{"pane": "%0", "text": "...", "truncated": false}`; `newWindow` and `typeText`
/// take `{}`. `openSession` takes `{}` too, but is still forwarded once the delay is up.
/// `VOICEMUX_UI_TEST_AGENT_CONTROL_REPLY_DELAY_MS` holds each canned answer back, so a test can see the call run.
@MainActor
final class RecordingVoiceMuxAppControl: VoiceMuxAppControlling {
    private let wrapped: any VoiceMuxAppControlling
    private(set) var calls: [String] = []
    /// Whether calls are recorded: only while the debug probe is active.
    let isRecording: Bool

    private let cannedReplies: [String: Any]
    private let cannedReplyDelay: Duration

    init(wrapping wrapped: any VoiceMuxAppControlling, environment: [String: String] = VoiceMuxProcessEnvironment.current) {
        self.wrapped = wrapped
        isRecording = AgentDebugProbeModel.isActive(in: environment)
        let json = environment["VOICEMUX_UI_TEST_AGENT_CONTROL_REPLIES"].map { Data($0.utf8) }
        cannedReplies = json.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        cannedReplyDelay = .milliseconds(Int(environment["VOICEMUX_UI_TEST_AGENT_CONTROL_REPLY_DELAY_MS"] ?? "") ?? 0)
    }

    /// The canned answer for `method`, after the configured delay.
    private func cannedReply(_ method: String) async -> [String: Any]? {
        guard let reply = cannedReplies[method] as? [String: Any] else { return nil }
        if cannedReplyDelay > .zero { try? await Task.sleep(for: cannedReplyDelay) }
        return reply
    }

    private func record(_ call: String) {
        guard isRecording else { return }
        calls.append(AgentControlCallFormat.line(call))
        AgentDebugProbeModel.shared.setControlCalls(calls)
    }

    var screen: AgentScreenState { wrapped.screen }

    func servers() -> [AgentServerSummary] {
        record("servers()")
        return wrapped.servers()
    }

    func sessions(onServer server: String) async throws -> [AgentSessionSummary] {
        record("sessions(\(server))")
        return try await wrapped.sessions(onServer: server)
    }

    @discardableResult
    func openSession(server: String, session: String) async throws -> Bool {
        record("openSession(\(server), \(session))")
        // Held back, then forwarded: Home shows the row being opened meanwhile.
        _ = await cannedReply("openSession")
        return try await wrapped.openSession(server: server, session: session)
    }

    func switchSession(_ session: String) throws {
        record("switchSession(\(session))")
        try wrapped.switchSession(session)
    }

    func goHome() async {
        record("goHome()")
        await wrapped.goHome()
    }

    func focusWindow(_ window: String) throws {
        record("focusWindow(\(window))")
        try wrapped.focusWindow(window)
    }

    func focusPane(_ pane: String) throws {
        record("focusPane(\(pane))")
        try wrapped.focusPane(pane)
    }

    func waitForFocus(window: String?, pane: String?) async {
        await wrapped.waitForFocus(window: window, pane: pane)
    }

    func setPaneZoomed(_ zoomed: Bool) throws {
        record("setPaneZoomed(\(zoomed))")
        try wrapped.setPaneZoomed(zoomed)
    }

    func readPane(_ pane: String?, lines: Int) async throws -> AgentPaneText {
        record("readPane(\(pane ?? "nil"), lines: \(lines))")
        if let reply = await cannedReply("readPane") {
            return AgentPaneText(
                pane: reply["pane"] as? String ?? pane ?? "%0",
                text: reply["text"] as? String ?? "",
                truncated: reply["truncated"] as? Bool ?? false
            )
        }
        return try await wrapped.readPane(pane, lines: lines)
    }

    func typeText(_ text: String, submit: Bool, pane: String?) async throws {
        record("typeText(\(text), submit: \(submit), pane: \(pane ?? "nil"))")
        if await cannedReply("typeText") != nil { return }
        try await wrapped.typeText(text, submit: submit, pane: pane)
    }

    func sendKeys(_ keys: [AgentKey], pane: String?) async throws {
        record("sendKeys(\(AgentControlCallFormat.keys(keys)), pane: \(pane ?? "nil"))")
        try await wrapped.sendKeys(keys, pane: pane)
    }

    func runCommand(_ command: String, pane: String?, budget: Duration) async throws -> AgentPaneText {
        record("runCommand(\(command), pane: \(pane ?? "nil"))")
        if let reply = await cannedReply("runCommand") {
            return AgentPaneText(
                pane: reply["pane"] as? String ?? pane ?? "%0",
                text: reply["text"] as? String ?? "",
                truncated: reply["truncated"] as? Bool ?? false,
                stillRunning: false
            )
        }
        return try await wrapped.runCommand(command, pane: pane, budget: budget)
    }

    /// Not recorded: the router asks it before run_command, and the recorded calls are the tools' own.
    func paneForegroundCommand(_ pane: String?) async -> String? {
        await wrapped.paneForegroundCommand(pane)
    }

    func newWindow(name: String?) throws {
        record("newWindow(name: \(name ?? "nil"))")
        // Synchronous, so a canned answer is never held back.
        guard cannedReplies["newWindow"] == nil else { return }
        try wrapped.newWindow(name: name)
    }

    func splitPane(_ direction: AgentSplitDirection, pane: String?) throws {
        record("splitPane(\(direction.rawValue), pane: \(pane ?? "nil"))")
        try wrapped.splitPane(direction, pane: pane)
    }

    func renameWindow(_ window: String, to name: String) throws {
        record("renameWindow(\(window), to: \(name))")
        try wrapped.renameWindow(window, to: name)
    }

    func runShortcut(named: String, pane: String?) async throws {
        record("runShortcut(\(named), pane: \(pane ?? "nil"))")
        try await wrapped.runShortcut(named: named, pane: pane)
    }

    func settings() -> TerminalSettings {
        record("settings()")
        return wrapped.settings()
    }

    func tmuxAlias(forShortcut name: String) -> TmuxAlias? {
        wrapped.tmuxAlias(forShortcut: name)
    }

    func settingSources() -> [TerminalSettingKey: TerminalSettingSource] {
        record("settingSources()")
        return wrapped.settingSources()
    }

    func updateSettings(theme: TerminalTheme?, fontSize: Float32?) async {
        record("updateSettings(theme: \(theme?.rawValue ?? "nil"), fontSize: \(fontSize.map { "\($0)" } ?? "nil"))")
        await wrapped.updateSettings(theme: theme, fontSize: fontSize)
    }

    func closePane(_ pane: String) throws {
        record("closePane(\(pane))")
        try wrapped.closePane(pane)
    }

    func closeWindow(_ window: String) throws {
        record("closeWindow(\(window))")
        try wrapped.closeWindow(window)
    }

    func killSession(_ session: String) async throws {
        record("killSession(\(session))")
        try await wrapped.killSession(session)
    }

    func disconnect(_ session: String?) async throws {
        record("disconnect(\(session ?? "nil"))")
        try await wrapped.disconnect(session)
    }

    func tmux(_ args: String) async throws -> String {
        record("tmux(\(args))")
        return try await wrapped.tmux(args)
    }

    /// Not recorded: the router asks it for every call it runs, and the log lists what tools did.
    func resolveTarget(tool: String, arguments: AgentToolArguments) -> AgentActionTarget? {
        wrapped.resolveTarget(tool: tool, arguments: arguments)
    }

}
#endif
