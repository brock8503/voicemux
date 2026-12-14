import Foundation
@testable import VoiceMux

/// Test double for `VoiceMuxAppControlling`.
///
/// Every call is appended to `calls` as `name(arg1, arg2: value)`: positional
/// arguments are bare values, labeled ones are `label: value`, optionals print
/// `nil` when absent, and the method name is the Swift base name. Examples:
/// `typeText(ls -la, submit: true)`, `readPane(nil, lines: 40)`,
/// `openSession(mac-mini, logs)`.
///
/// Newlines and carriage returns in arguments are recorded as the two-character
/// sequences `\n` and `\r`, so each call stays on one line.
///
/// `sendKeys` records each key as one token, tokens separated by a space:
/// modifiers in the fixed order `C-`, `M-`, `S-`, then the base key, which is
/// the character itself or one of Enter, Escape, Tab, BackTab, Backspace, Up,
/// Down, Left, Right, Home, End, PageUp, PageDown, Delete, Insert, F1 to F12.
/// The target pane follows as `pane: %id` or `pane: nil`. Example:
/// `sendKeys(C-M-S-Up C-c, pane: nil)`.
///
/// Set `errors["methodName"]` to make that method throw after recording, and
/// add a method name to `hangingMethods` to make that async method wait until
/// its task is cancelled (supported by `readPane`, `runCommand` and `paneForegroundCommand`, which then
/// answers zsh too late).
///
/// `paneForegroundCommand` is not recorded. It answers from `liveCommands` when the pane is listed
/// there, else from the pane's `command` in `screenValue`.
/// `runCommand` keeps the budget it was given in `runCommandBudgets`.
///
/// `resolveTarget` is not recorded either; it resolves against `screenValue` as the live control does.
/// `onCall`, when set, is told each recorded call as it is recorded, so a test can look at other state
/// at the moment a handler reaches the control.
@MainActor
final class FakeVoiceMuxAppControl: VoiceMuxAppControlling {
    var calls: [String] = []
    var errors: [String: Error] = [:]
    var hangingMethods: Set<String> = []

    var screenValue: AgentScreenState = .home
    var serversValue: [AgentServerSummary] = []
    var sessionsValue: [AgentSessionSummary] = []
    var paneText = AgentPaneText(pane: "%1", text: "", truncated: false)
    var commandResult = AgentPaneText(pane: "%1", text: "", truncated: false)
    var settingsValue = TerminalSettings.default
    var tmuxOutput = ""
    var openSessionShown = true
    var liveCommands: [String: String?] = [:]
    private(set) var runCommandBudgets: [Duration] = []
    /// When set, `paneForegroundCommand` answers with it, so a test can hold the answer.
    /// Runs inside `openSession` after it is recorded, so a test can hold a jump in flight.
    var openSessionGate: (@MainActor () async -> Void)?
    var foregroundAnswer: (@MainActor () async -> String?)?
    /// How many hanging `paneForegroundCommand` calls were cancelled.
    private(set) var foregroundCancellations = 0
    var onCall: (@MainActor (String) -> Void)?

    var screen: AgentScreenState { screenValue }

    private func log(_ call: String) {
        let line = AgentControlCallFormat.line(call)
        calls.append(line)
        onCall?(line)
    }

    func resolveTarget(tool: String, arguments: AgentToolArguments) -> AgentActionTarget? {
        AgentActionTarget.resolve(tool: tool, arguments: arguments, on: screenValue)
    }

    private func record(_ call: String, _ method: String = #function) throws {
        log(call)
        let name = String(method.prefix { $0 != "(" })
        if let error = errors[name] { throw error }
    }

    private func hangIfAsked(_ method: String = #function) async throws {
        let name = String(method.prefix { $0 != "(" })
        guard hangingMethods.contains(name) else { return }
        while true { try await Task.sleep(for: .seconds(60)) }
    }

    func servers() -> [AgentServerSummary] {
        log("servers()")
        return serversValue
    }

    func sessions(onServer server: String) async throws -> [AgentSessionSummary] {
        try record("sessions(\(server))")
        return sessionsValue
    }

    @discardableResult
    func openSession(server: String, session: String) async throws -> Bool {
        try record("openSession(\(server), \(session))")
        await openSessionGate?()
        return openSessionShown
    }

    func switchSession(_ session: String) throws { try record("switchSession(\(session))") }

    func goHome() async { log("goHome()") }

    func focusWindow(_ window: String) throws { try record("focusWindow(\(window))") }

    func focusPane(_ pane: String) throws { try record("focusPane(\(pane))") }

    func setPaneZoomed(_ zoomed: Bool) throws { try record("setPaneZoomed(\(zoomed))") }


    func readPane(_ pane: String?, lines: Int) async throws -> AgentPaneText {
        try record("readPane(\(pane ?? "nil"), lines: \(lines))")
        try await hangIfAsked()
        return paneText
    }

    func typeText(_ text: String, submit: Bool, pane: String?) async throws {
        try record("typeText(\(text), submit: \(submit), pane: \(pane ?? "nil"))")
    }

    func sendKeys(_ keys: [AgentKey], pane: String?) async throws {
        try record("sendKeys(\(AgentControlCallFormat.keys(keys)), pane: \(pane ?? "nil"))")
    }

    func runCommand(_ command: String, pane: String?, budget: Duration) async throws -> AgentPaneText {
        runCommandBudgets.append(budget)
        try record("runCommand(\(command), pane: \(pane ?? "nil"))")
        try await hangIfAsked()
        return commandResult
    }

    func paneForegroundCommand(_ pane: String?) async -> String? {
        if let foregroundAnswer { return await foregroundAnswer() }
        if hangingMethods.contains("paneForegroundCommand") {
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(60)) }
            foregroundCancellations += 1
            return "zsh"
        }
        guard case .terminal(let state) = screenValue, state.backend == .tmux,
              let id = pane ?? state.focusedPane else { return nil }
        if let live = liveCommands[id] { return live }
        return state.panes.first { $0.id == id }?.command
    }

    func newWindow(name: String?) throws { try record("newWindow(name: \(name ?? "nil"))") }

    func splitPane(_ direction: AgentSplitDirection, pane: String?) throws {
        try record("splitPane(\(direction.rawValue), pane: \(pane ?? "nil"))")
    }

    func renameWindow(_ window: String, to name: String) throws {
        try record("renameWindow(\(window), to: \(name))")
    }

    func runShortcut(named: String, pane: String?) async throws { try record("runShortcut(\(named), pane: \(pane ?? "nil"))") }

    var settingSourcesValue: [TerminalSettingKey: TerminalSettingSource] = [:]

    func settingSources() -> [TerminalSettingKey: TerminalSettingSource] { settingSourcesValue }

    /// The tmux alias each shortcut name runs, as the shown server's config resolves it.
    var tmuxAliases: [String: TmuxAlias] = [:]

    func tmuxAlias(forShortcut name: String) -> TmuxAlias? { tmuxAliases[name] }

    func settings() -> TerminalSettings {
        log("settings()")
        return settingsValue
    }

    func updateSettings(theme: TerminalTheme?, fontSize: Float32?) async {
        log("updateSettings(theme: \(theme?.rawValue ?? "nil"), fontSize: \(fontSize.map { "\($0)" } ?? "nil"))")
    }

    func closePane(_ pane: String) throws { try record("closePane(\(pane))") }

    func closeWindow(_ window: String) throws { try record("closeWindow(\(window))") }

    func killSession(_ session: String) async throws { try record("killSession(\(session))") }

    func disconnect(_ session: String?) async throws { try record("disconnect(\(session ?? "nil"))") }

    func tmux(_ args: String) async throws -> String {
        try record("tmux(\(args))")
        return tmuxOutput
    }

}
