import Foundation

/// The words an approval card uses: what the call will do, in plain words, the verb on its confirm button, and
/// where it will happen.
///
/// Every name taken from the call or the screen is escaped with `VoiceMuxToolRouter.escapingNonPrintables`, so a
/// line break or terminal escape in a window or session name can't change what the card appears to say. The
/// exact text or command is the request's `detail`, which the router has already escaped.
@MainActor enum AgentApprovalCopy {
    /// The confirm verb for a tool without copy of its own.
    static let fallbackVerb = "Allow"

    /// The action in plain words, as "Run a command" or "Close window 2:server". Windows are named from
    /// `screen` by the id the request was pinned to, so the card names the window that will close.
    static func title(for request: AgentApprovalRequest, screen: AgentScreenState) -> String {
        if request.isMCP { return hostTitle(request.call.name) }
        if let fixed = fixedTitles[request.toolName] { return fixed }
        return namedTitle(request, arguments: try? AgentToolArguments(request.call.arguments), screen: screen)
            ?? request.title
    }

    /// The titles that name nothing from the call.
    private static let fixedTitles = [
        "send_keys": "Send keys to the terminal", "run_command": "Run a command", "split_pane": "Split the pane",
        "update_settings": "Change terminal settings", "tmux": "Run a tmux command"
    ]

    /// The title of a tool that names what it types, creates, runs or closes, or nil for a tool without copy.
    private static func namedTitle(
        _ request: AgentApprovalRequest, arguments args: AgentToolArguments?, screen: AgentScreenState
    ) -> String? {
        func string(_ key: String) -> String? {
            (try? args?.stringIfPresent(key)).flatMap { $0 }.map(VoiceMuxToolRouter.escapingNonPrintables)
        }
        switch request.toolName {
        case "type_text":
            let submits = (try? args?.bool("submit", default: false)) ?? false
            return submits ? "Type into the terminal and press Return" : "Type into the terminal"
        case "new_window":
            return string("name").map { "Create window \($0)" } ?? "Create a window"
        case "rename_window":
            return "Rename window \(windowLabel(request, screen: screen) ?? "")".trimmed
        case "run_shortcut":
            return string("name").map { "Run shortcut \($0)" } ?? "Run a shortcut"
        case "close_pane":
            return string("pane").map { "Close pane \($0)" } ?? "Close the pane"
        case "close_window":
            return "Close window \(windowLabel(request, screen: screen) ?? "")".trimmed
        case "kill_session":
            return string("session").map { "Kill session \($0)" } ?? "Kill a session"
        case "disconnect":
            return string("session").map { "Disconnect from \($0)" } ?? "Disconnect from this session"
        default:
            return nil
        }
    }

    /// The line a card shows under its `title`: the call's exact text or target, except a window the title already
    /// names, which the card would otherwise name twice ("Close window 2:server" over "\"server\" (@3)").
    nonisolated static func shownDetail(toolName: String, title: String, detail: String) -> String {
        switch toolName {
        case "close_window" where title != "Close window": ""
        default: detail
        }
    }

    /// The action of a host server (MCP) tool in plain words: "Run a command on the host".
    static func hostTitle(_ toolName: String) -> String {
        switch toolName {
        case "host_run": "Run a command on the host"
        case "host_send_keys": "Type into a host pane"
        case "host_new_window": "Open a host window"
        default: "Use \(VoiceMuxToolRouter.escapingNonPrintables(toolName)) on the host"
        }
    }

    /// The confirm button's verb: "Run", or for a destructive tool the verb of its action ("Close", "Kill").
    static func confirmVerb(for request: AgentApprovalRequest) -> String {
        if request.isMCP {
            switch request.call.name {
            case "host_run": return "Run"
            case "host_send_keys": return "Send"
            case "host_new_window": return "Open"
            default: return fallbackVerb
            }
        }
        return switch request.toolName {
        case "type_text": "Type"
        case "send_keys": "Send"
        case "run_command", "run_shortcut", "tmux": "Run"
        case "new_window": "Create"
        case "split_pane": "Split"
        case "rename_window": "Rename"
        case "update_settings": "Change"
        case "close_pane", "close_window": "Close"
        case "kill_session": "Kill"
        case "disconnect": "Disconnect"
        default: fallbackVerb
        }
    }

    /// Where the call will act, as "in 2:server · ~/svc/api" for a pane, "in work on mac-mini" for a window or a
    /// session tool (the session it was pinned to; "on mac-mini" when it wasn't pinned), and "in work:1 on mac-mini
    /// via host server" for one asked for by the host MCP server: the tmux target the call names (`hostTarget`) and
    /// the host server's name from Settings (`hostServer`), each left out when unknown, never anything from the
    /// screen, since the host server may reach the same tmux session the app shows, or another. A tool that names the session it acts on, kill_session or
    /// disconnect with a `session`, or any tool whose `session` is not the pinned or shown one, names that
    /// session instead: "session logs on mac-mini". Nil when there is nothing on screen to name.
    static func location(for request: AgentApprovalRequest, screen: AgentScreenState) -> String? {
        if request.isMCP {
            let place = request.hostTarget.map { "in \(VoiceMuxToolRouter.escapingNonPrintables($0))" }
            let host = request.hostServer.map { "on \(VoiceMuxToolRouter.escapingNonPrintables($0))" }
            return ([place, host].compactMap { $0 } + ["via host server"]).joined(separator: " ")
        }
        let state: AgentTerminalState?
        if case .terminal(let terminal) = screen { state = terminal } else { state = nil }
        let server = state.map { VoiceMuxToolRouter.escapingNonPrintables($0.server) }
        guard let state, let server else { return nil }
        if let session = targetSession(request, shown: state.session) {
            return "session \(VoiceMuxToolRouter.escapingNonPrintables(session)) on \(pinnedServer(request) ?? server)"
        }
        switch request.target {
        case .pane(let paneID)?:
            guard let pane = state.panes.first(where: { $0.id == paneID }) else {
                return "in pane \(VoiceMuxToolRouter.escapingNonPrintables(paneID))"
            }
            let window = state.windows.first { $0.id == pane.window }.map(label(of:))
            let path = pane.path.map { VoiceMuxToolRouter.escapingNonPrintables(abbreviatingHome($0)) }
            let place = window.map { "in \($0)" } ?? "in pane \(VoiceMuxToolRouter.escapingNonPrintables(paneID))"
            return [place, path].compactMap { $0 }.joined(separator: " · ")
        case .window?:
            let session = VoiceMuxToolRouter.escapingNonPrintables(request.scope?.session ?? state.session)
            return "in \(session) on \(pinnedServer(request) ?? server)"
        case nil:
            guard let session = request.scope?.session else { return "on \(server)" }
            return "in \(VoiceMuxToolRouter.escapingNonPrintables(session)) on \(pinnedServer(request) ?? server)"
        }
    }

    /// `path` with a home directory (`/Users/<name>`, `/home/<name>` or `/root`) written as `~`.
    static func abbreviatingHome(_ path: String) -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        // "/Users/kim/x" splits into "", "Users", "kim", "x".
        let homeLength: Int
        if parts.count >= 3, parts[0].isEmpty, parts[1] == "Users" || parts[1] == "home", !parts[2].isEmpty {
            homeLength = 3
        } else if parts.count >= 2, parts[0].isEmpty, parts[1] == "root" {
            homeLength = 2
        } else {
            return path
        }
        let rest = parts.dropFirst(homeLength)
        return rest.isEmpty ? "~" : "~/" + rest.joined(separator: "/")
    }

    /// The session the request acts on when the card must name it: the `session` argument of kill_session or
    /// disconnect, or of any other tool when it differs from the session pinned or shown. Not escaped.
    private static func targetSession(_ request: AgentApprovalRequest, shown: String) -> String? {
        let args = try? AgentToolArguments(request.call.arguments)
        guard let session = (try? args?.stringIfPresent("session")).flatMap({ $0 }) else { return nil }
        if ["kill_session", "disconnect"].contains(request.toolName) { return session }
        return session == (request.scope?.session ?? shown) ? nil : session
    }

    /// The server the request was pinned to, escaped.
    private static func pinnedServer(_ request: AgentApprovalRequest) -> String? {
        request.scope.map { VoiceMuxToolRouter.escapingNonPrintables($0.server) }
    }

    // MARK: Windows

    /// The window the request acts on, as "2:server": the window it was pinned to, else the one its
    /// `window` argument names on screen, else that argument itself.
    private static func windowLabel(_ request: AgentApprovalRequest, screen: AgentScreenState) -> String? {
        let windows: [AgentWindowSummary]
        if case .terminal(let state) = screen { windows = state.windows } else { windows = [] }
        if case .window(let id)? = request.target, let window = windows.first(where: { $0.id == id }) {
            return label(of: window)
        }
        let argument = (try? AgentToolArguments(request.call.arguments).stringIfPresent("window")).flatMap { $0 }
        guard let argument else { return nil }
        if let window = try? VoiceMuxAppControl.resolveWindow(argument, in: windows) { return label(of: window) }
        return VoiceMuxToolRouter.escapingNonPrintables(argument)
    }

    /// "2:server", or the name alone when the index isn't known.
    private static func label(of window: AgentWindowSummary) -> String {
        let name = VoiceMuxToolRouter.escapingNonPrintables(window.name)
        return window.index.map { "\($0):\(name)" } ?? name
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespaces) }
}
