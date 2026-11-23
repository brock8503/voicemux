import Combine
import Foundation

/// What a tool call acts on, resolved when it starts running.
///
/// `window` and `pane` are ids (`@2`, `%3`), as `AgentApprovalTarget` names them. A pane tool called without a
/// `pane` is resolved to the pane focused when it starts, so `pane` is nil only when the call has no pane
/// target: a window or session tool, or no pane was focused. `paneCommand` and `panePath` are what the
/// screen listed for that pane then. `server` is the server on screen when it started (its display name, as
/// `AgentTerminalState.server` names it), nil on Home: tmux ids and session names repeat across servers, so a
/// target is only the same as one on screen when the server is too.
struct AgentActionTarget: Equatable, Sendable {
    let server: String?
    let session: String
    let window: String?
    let pane: String?
    let paneCommand: String?
    let panePath: String?

    /// The target of `tool` called with `arguments` while `screen` is shown, nil when there is nothing to
    /// name: a terminal tool on Home, or a tool that acts on nothing in a session.
    @MainActor static func resolve(tool: String, arguments: AgentToolArguments, on screen: AgentScreenState) -> AgentActionTarget? {
        let named = { (key: String) in (try? arguments.stringIfPresent(key)).flatMap { $0 } }
        let server: String? = if case .terminal(let state) = screen { state.server } else { nil }
        // Tools that name their session act on it from anywhere, Home included.
        switch tool {
        case "kill_session", "switch_session", "open_session":
            return named("session").map { session(of: $0, on: server) }
        case "open_herdr_workspace":
            return named("workspace").map { session(of: $0, on: server) }
        default:
            break
        }
        guard case .terminal(let state) = screen else { return nil }
        switch tool {
        case "read_pane", "type_text", "send_keys", "run_command", "split_pane", "run_shortcut", "zoom_pane",
             "focus_pane", "close_pane":
            // zoom_pane takes no pane: it acts on the focused one.
            let paneID = tool == "zoom_pane" ? state.focusedPane : named("pane") ?? state.focusedPane
            guard let paneID else { return session(of: state.session, on: state.server, window: state.focusedWindow) }
            let pane = state.panes.first { $0.id == paneID }
            return AgentActionTarget(
                server: state.server, session: state.session, window: pane?.window, pane: paneID,
                paneCommand: pane?.command, panePath: pane?.path)
        case "focus_window", "rename_window", "close_window":
            let window = named("window").flatMap { try? RemuxAppControl.resolveWindow($0, in: state.windows) }
            return session(of: state.session, on: state.server, window: window?.id)
        case "new_window", "tmux":
            return session(of: state.session, on: state.server)
        default:
            return nil
        }
    }

    private static func session(of session: String, on server: String?, window: String? = nil) -> AgentActionTarget {
        AgentActionTarget(server: server, session: session, window: window, pane: nil, paneCommand: nil, panePath: nil)
    }
}

/// One tool call the agent ran, from when its handler started.
struct AgentAction: Equatable, Identifiable, Sendable {
    enum Outcome: Equatable, Sendable { case succeeded, failed }

    /// The call id.
    let id: String
    let tool: String
    /// The word the terminal labels it with, from `AgentActionVerb`.
    let verb: String
    let target: AgentActionTarget
    let startedAt: ContinuousClock.Instant
    /// Nil while it runs.
    var endedAt: ContinuousClock.Instant?
    /// Nil while it runs.
    var outcome: Outcome?
}

/// The label for each tool's action, nil for a tool the terminal shows nothing for.
enum AgentActionVerb {
    static func verb(for tool: String, arguments: AgentToolArguments) -> String? {
        switch tool {
        case "read_pane": "reading"
        case "type_text", "send_keys": "typing"
        case "run_command", "tmux", "run_shortcut": "running"
        case "focus_window", "focus_pane", "switch_session", "open_session", "open_herdr_workspace": "focused"
        case "zoom_pane": (try? arguments.bool("zoomed")).map { $0 ? "zoomed" : "unzoomed" }
        case "new_window": "new window"
        case "split_pane": "split"
        case "rename_window": "renamed"
        case "close_pane", "close_window": "closing"
        case "kill_session": "ending session"
        // Reads without a pane, go_home, update_settings and disconnect act on nothing the terminal can outline.
        default: nil
        }
    }
}

/// The agent's recent tool calls, as `RemuxToolRouter` runs them, for the terminal to show.
///
/// Keeps the last `capacity` actions. When more arrive, finished ones are dropped first, oldest first, so a
/// long-running call stays listed until it ends.
@MainActor final class AgentActivityTracker: ObservableObject {
    static let capacity = 20

    @Published private(set) var actions: [AgentAction] = []

    /// Records that `callID` started running. An earlier action under the same id is replaced.
    func begin(callID: String, tool: String, verb: String, target: AgentActionTarget) {
        var next = actions.filter { $0.id != callID }
        next.append(AgentAction(id: callID, tool: tool, verb: verb, target: target, startedAt: .now))
        while next.count > Self.capacity {
            let drop = next.firstIndex { $0.endedAt != nil } ?? next.startIndex
            next.remove(at: drop)
        }
        actions = next
    }

    /// Records that the running action `callID` finished. Does nothing when no such action is running.
    func end(callID: String, succeeded: Bool) {
        guard let index = actions.lastIndex(where: { $0.id == callID && $0.endedAt == nil }) else { return }
        actions[index].endedAt = .now
        actions[index].outcome = succeeded ? .succeeded : .failed
    }
}
