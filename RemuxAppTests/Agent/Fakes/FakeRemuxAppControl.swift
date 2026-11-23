import Foundation
@testable import Remux

/// Test double for `RemuxAppControlling`.
///
/// Every call is appended to `calls` as `name(arg1, arg2: value)`: positional
/// arguments are bare values, labeled ones are `label: value`, optionals print
/// `nil` when absent, and the method name is the Swift base name. Examples:
/// `typeText(ls -la, submit: true)`, `readPane(nil, lines: 40)`,
/// `openSession(mac-mini, logs)`.
///
/// Set `errors["methodName"]` to make that method throw after recording.
@MainActor
final class FakeRemuxAppControl: RemuxAppControlling {
    var calls: [String] = []
    var errors: [String: Error] = [:]

    var screenValue: AgentScreenState = .home
    var serversValue: [AgentServerSummary] = []
    var sessionsValue: [AgentSessionSummary] = []
    var paneText = AgentPaneText(pane: "%1", text: "", truncated: false)
    var commandResult = AgentPaneText(pane: "%1", text: "", truncated: false)
    var settingsValue = TerminalSettings.default
    var tmuxOutput = ""
    var agentsValue: [AgentHerdrAgentSummary] = []

    var screen: AgentScreenState { screenValue }

    private func record(_ call: String, _ method: String = #function) throws {
        calls.append(call)
        let name = String(method.prefix { $0 != "(" })
        if let error = errors[name] { throw error }
    }

    func servers() -> [AgentServerSummary] {
        calls.append("servers()")
        return serversValue
    }

    func sessions(onServer server: String) async throws -> [AgentSessionSummary] {
        try record("sessions(\(server))")
        return sessionsValue
    }

    func openSession(server: String, session: String) async throws {
        try record("openSession(\(server), \(session))")
    }

    func switchSession(_ session: String) throws { try record("switchSession(\(session))") }

    func goHome() async { calls.append("goHome()") }

    func focusWindow(_ window: String) throws { try record("focusWindow(\(window))") }

    func focusPane(_ pane: String) throws { try record("focusPane(\(pane))") }

    func setPaneZoomed(_ zoomed: Bool) throws { try record("setPaneZoomed(\(zoomed))") }

    func openHerdrWorkspace(_ workspace: String) throws { try record("openHerdrWorkspace(\(workspace))") }

    func readPane(_ pane: String?, lines: Int) async throws -> AgentPaneText {
        try record("readPane(\(pane ?? "nil"), lines: \(lines))")
        return paneText
    }

    func typeText(_ text: String, submit: Bool) throws {
        try record("typeText(\(text), submit: \(submit))")
    }

    func sendKeys(_ keys: [AgentKey]) throws { try record("sendKeys(\(keys.map(Self.describe).joined(separator: " ")))") }

    func runCommand(_ command: String, pane: String?) async throws -> AgentPaneText {
        try record("runCommand(\(command), pane: \(pane ?? "nil"))")
        return commandResult
    }

    func newWindow(name: String?) throws { try record("newWindow(name: \(name ?? "nil"))") }

    func splitPane(_ direction: AgentSplitDirection) throws { try record("splitPane(\(direction.rawValue))") }

    func renameWindow(_ window: String, to name: String) throws {
        try record("renameWindow(\(window), to: \(name))")
    }

    func runShortcut(named: String) async throws { try record("runShortcut(\(named))") }

    func settings() -> TerminalSettings {
        calls.append("settings()")
        return settingsValue
    }

    func updateSettings(theme: TerminalTheme?, fontSize: Float32?) async {
        calls.append("updateSettings(theme: \(theme?.rawValue ?? "nil"), fontSize: \(fontSize.map { "\($0)" } ?? "nil"))")
    }

    func closePane(_ pane: String) throws { try record("closePane(\(pane))") }

    func closeWindow(_ window: String) throws { try record("closeWindow(\(window))") }

    func killSession(_ session: String) async throws { try record("killSession(\(session))") }

    func disconnect(_ session: String?) async throws { try record("disconnect(\(session ?? "nil"))") }

    func tmux(_ args: String) async throws -> String {
        try record("tmux(\(args))")
        return tmuxOutput
    }

    func agents() -> [AgentHerdrAgentSummary] {
        calls.append("agents()")
        return agentsValue
    }

    private static func describe(_ key: AgentKey) -> String {
        var prefix = ""
        if key.control { prefix += "C-" }
        if key.meta { prefix += "M-" }
        if key.shift { prefix += "S-" }
        let base: String
        switch key.base {
        case .character(let c): base = String(c)
        case .enter: base = "Enter"
        case .escape: base = "Escape"
        case .tab: base = "Tab"
        case .backTab: base = "BackTab"
        case .backspace: base = "Backspace"
        case .up: base = "Up"
        case .down: base = "Down"
        case .left: base = "Left"
        case .right: base = "Right"
        case .home: base = "Home"
        case .end: base = "End"
        case .pageUp: base = "PageUp"
        case .pageDown: base = "PageDown"
        }
        return prefix + base
    }
}
