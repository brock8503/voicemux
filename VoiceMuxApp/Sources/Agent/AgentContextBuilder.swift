import Foundation

/// Where the user is in VoiceMux, as the agent is told. `screen` is `"home"` or `"terminal"`.
struct AgentContextSnapshot: Equatable, Sendable {
    var screen: String
    var server: String?
    var session: String?
    /// The window's name. tmux's window index isn't known here, so none is made up.
    var window: String?
    var pane: String?
    var paneCommand: String?
    var panePath: String?

    init(
        screen: String,
        server: String? = nil,
        session: String? = nil,
        window: String? = nil,
        pane: String? = nil,
        paneCommand: String? = nil,
        panePath: String? = nil
    ) {
        self.screen = screen
        self.server = server
        self.session = session
        self.window = window
        self.pane = pane
        self.paneCommand = paneCommand
        self.panePath = panePath
    }

    static let home = AgentContextSnapshot(screen: "home")
}

/// Turns an `AgentContextSnapshot` into the conversation's dynamic variables at start and into a
/// one-sentence contextual update when it changes during a conversation. Both are scrubbed, as the tools'
/// results are: window names, paths and commands can hold secrets.
enum AgentContextBuilder {
    private static let redactor = AgentSecretRedactor()

    static func dynamicVariables(from snapshot: AgentContextSnapshot) -> [String: String] {
        let fields: [(String, String?)] = [
            ("remux_screen", snapshot.screen),
            ("remux_server", snapshot.server),
            ("remux_session", snapshot.session),
            ("remux_window", snapshot.window),
            ("remux_pane", snapshot.pane),
            ("remux_pane_command", snapshot.paneCommand),
            ("remux_pane_path", snapshot.panePath),
        ]
        var variables: [String: String] = [:]
        for (key, value) in fields {
            if let value { variables[key] = redactor.scrub(value) }
        }
        return variables
    }

    /// A sentence for the agent describing the move from `old` to `new`, or nil when nothing changed.
    static func contextUpdate(from old: AgentContextSnapshot?, to new: AgentContextSnapshot) -> String? {
        unscrubbedUpdate(from: old, to: new).map(redactor.scrub)
    }

    private static func unscrubbedUpdate(from old: AgentContextSnapshot?, to new: AgentContextSnapshot) -> String? {
        guard old != new else { return nil }
        guard new.screen == "terminal" else {
            if old == nil { return "User is on the \(new.screen) screen." }
            return "User went back to the \(new.screen) screen."
        }

        let sameSession = old?.screen == "terminal" && old?.server == new.server && old?.session == new.session
        guard sameSession, let old else {
            let parts = [sessionPart(of: new), windowPart(of: new), panePart(of: new)].compactMap { $0 }
            guard !parts.isEmpty else { return "User opened a terminal." }
            return "User switched to \(parts.joined(separator: ", "))."
        }

        let inSession = sessionPart(of: new).map { " in \($0)" } ?? ""
        if old.window != new.window || old.pane != new.pane {
            let parts = [windowPart(of: new), panePart(of: new)].compactMap { $0 }
            guard !parts.isEmpty else { return "User left the pane they were in\(inSession)." }
            return "User moved to \(parts.joined(separator: ", "))\(inSession)."
        }
        guard let pane = panePart(of: new) else { return nil }
        return "User is in \(pane)\(inSession)."
    }

    private static func sessionPart(of snapshot: AgentContextSnapshot) -> String? {
        switch (snapshot.session, snapshot.server) {
        case let (session?, server?): return "session \(session) on \(server)"
        case let (session?, nil): return "session \(session)"
        case let (nil, server?): return "server \(server)"
        case (nil, nil): return nil
        }
    }

    private static func windowPart(of snapshot: AgentContextSnapshot) -> String? {
        snapshot.window.map { "window \($0)" }
    }

    private static func panePart(of snapshot: AgentContextSnapshot) -> String? {
        guard let pane = snapshot.pane else { return nil }
        var text = "pane \(pane)"
        if let command = snapshot.paneCommand { text += " running \(command)" }
        if let path = snapshot.panePath { text += " in \(path)" }
        return text
    }
}
