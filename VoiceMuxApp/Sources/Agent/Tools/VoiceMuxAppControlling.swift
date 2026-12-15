import Foundation

/// The app surface agent tools drive. Windows and panes are addressed by tmux
/// index or name ("2", "server") and `%id` respectively; resolution lives in
/// the live implementation.
///
/// Methods that take `pane: String?` act on that pane when it is given and on
/// the focused pane when it is nil. The router passes the pane an approval
/// was granted for, so focus changes while the user decides can't redirect it.
/// `screen`'s terminal `panes` must list every pane in the session: the
/// router refuses an approved call whose pane is no longer listed.
@MainActor protocol VoiceMuxAppControlling: AnyObject {
    var screen: AgentScreenState { get }
    func servers() -> [AgentServerSummary]
    func sessions(onServer server: String) async throws -> [AgentSessionSummary]
    /// True once the session is on screen; false when it wasn't shown within the wait.
    @discardableResult
    func openSession(server: String, session: String) async throws -> Bool
    func switchSession(_ session: String) throws
    func goHome() async
    func focusWindow(_ window: String) throws
    func focusPane(_ pane: String) throws
    /// Waits, briefly, until the screen shows `window` (or `pane`) focused: tmux tells the app about a switch a round
    /// trip after it was asked for. At once for a control that switches at once.
    func waitForFocus(window: String?, pane: String?) async
    func setPaneZoomed(_ zoomed: Bool) throws
    func readPane(_ pane: String?, lines: Int) async throws -> AgentPaneText
    func typeText(_ text: String, submit: Bool, pane: String?) async throws
    func sendKeys(_ keys: [AgentKey], pane: String?) async throws
    /// `budget` is the time the router has left for the call; the reply must come within it.
    func runCommand(_ command: String, pane: String?, budget: Duration) async throws -> AgentPaneText
    /// The foreground program of `pane` (else the focused pane), asked live rather than read from
    /// `screen`. Nil when unknown.
    func paneForegroundCommand(_ pane: String?) async -> String?
    func newWindow(name: String?) throws
    func splitPane(_ direction: AgentSplitDirection, pane: String?) throws
    func renameWindow(_ window: String, to name: String) throws
    func runShortcut(named: String, pane: String?) async throws
    /// The tmux alias `runShortcut(named:)` would run for `name`, for its approval card to show what it sends;
    /// nil when a device shortcut has that title or no alias of the shown server matches.
    func tmuxAlias(forShortcut name: String) -> TmuxAlias?
    func settings() -> TerminalSettings
    /// Where each setting on screen comes from.
    func settingSources() -> [TerminalSettingKey: TerminalSettingSource]
    func updateSettings(theme: TerminalTheme?, fontSize: Float32?) async
    func closePane(_ pane: String) throws
    func closeWindow(_ window: String) throws
    func killSession(_ session: String) async throws
    func disconnect(_ session: String?) async throws
    func tmux(_ args: String) async throws -> String
    /// What `tool` called with `arguments` acts on now, for the activity the terminal shows: a missing `pane` is
    /// the focused pane's id, a window argument the window's id. Nil when it acts on nothing on screen.
    func resolveTarget(tool: String, arguments: AgentToolArguments) -> AgentActionTarget?
}

enum AgentSplitDirection: String, Equatable, Sendable, Encodable { case right, down }

struct AgentKey: Equatable, Sendable {
    enum Base: Equatable, Sendable {
        case character(Character)
        case enter, escape, tab, backTab, backspace
        case up, down, left, right
        case home, end, pageUp, pageDown
        case delete, insert
        /// F1 through F12.
        case function(Int)
        /// A keypad key, by tmux's name without its `KP`: `5`, `Enter`, `.`.
        case keypad(String)
    }

    var base: Base
    var control: Bool
    var meta: Bool
    var shift: Bool
}

struct AgentPaneText: Equatable, Sendable, Encodable {
    var pane: String
    var text: String
    var truncated: Bool
    /// For run_command: whether the pane's program hadn't returned to a shell when the text was read.
    /// Nil, and left out, for a plain read.
    var stillRunning: Bool? = nil
    /// For run_command: what the model should do when the command may still be running.
    var note: String? = nil

    private enum CodingKeys: String, CodingKey {
        case pane, text, truncated
        case stillRunning = "still_running"
        case note
    }
}

enum AgentScreenState: Equatable, Sendable {
    case home
    case terminal(AgentTerminalState)
}

/// Encodes as an object whose `screen` key is `home` or `terminal`; a
/// terminal adds the flat `AgentTerminalState` fields beside it.
extension AgentScreenState: Encodable {
    private enum CodingKeys: String, CodingKey { case screen }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .home:
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode("home", forKey: .screen)
        case .terminal(let state):
            try state.encode(to: encoder)
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode("terminal", forKey: .screen)
        }
    }
}

struct AgentTerminalState: Equatable, Sendable, Encodable {
    enum Backend: String, Equatable, Sendable, Encodable { case tmux }

    var server: String
    var session: String
    var backend: Backend
    var windows: [AgentWindowSummary]
    var focusedWindow: String?
    var focusedPane: String?
    var panes: [AgentPaneSummary]
    /// Why the session has no live windows: "connecting", "reconnecting", "ended" or "disconnected"; left out while
    /// it is connected.
    var connection: String?
}

struct AgentWindowSummary: Equatable, Sendable, Encodable {
    var id: String
    var index: Int?
    var name: String
    var active: Bool
    /// True when one pane fills the window and the others are hidden behind it; left out otherwise.
    var zoomed: Bool?
}

struct AgentPaneSummary: Equatable, Sendable, Encodable {
    var id: String
    var window: String
    var command: String?
    var path: String?
    var active: Bool
}

struct AgentServerSummary: Equatable, Sendable, Encodable {
    var name: String
    var host: String
    var sessionCount: Int?
}

struct AgentSessionSummary: Equatable, Sendable, Encodable {
    var name: String
    var backend: String
    var attached: Bool
}

enum AgentControlError: LocalizedError, Equatable {
    case noTerminal
    case notFound(kind: String, name: String, hint: String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .noTerminal: return "No terminal is open. Call open_session first."
        case .notFound(let kind, let name, let hint): return "No \(kind) named \(name). \(hint)"
        case .failed(let message): return message
        }
    }
}

extension VoiceMuxAppControlling {
    func waitForFocus(window: String?, pane: String?) async {}
}
