import SwiftUI

/// The Home row the agent is opening right now: the latest running `open_session` call.
struct AgentHomeHighlight: Equatable {
    let server: String
    let session: String

    private static let prefix = "server: \""
    private static let separator = "\", session: \""
    private static let suffix = "\""

    static func make(_ transcript: [AgentTranscriptItem]) -> AgentHomeHighlight? {
        for item in transcript.reversed() {
            guard case .tool(let record) = item, record.name == "open_session", record.status == .running else { continue }
            if let parsed = parse(record.summary) { return parsed }
        }
        return nil
    }

    /// Parses `server: "<s>", session: "<n>"` as `AgentToolSummary.format` writes it (values are not escaped).
    private static func parse(_ summary: String) -> AgentHomeHighlight? {
        guard summary.hasPrefix(prefix), summary.hasSuffix(suffix),
              let split = summary.range(of: separator, range: summary.index(summary.startIndex, offsetBy: prefix.count)..<summary.endIndex)
        else { return nil }
        let server = String(summary[summary.index(summary.startIndex, offsetBy: prefix.count)..<split.lowerBound])
        let session = String(summary[split.upperBound..<summary.index(before: summary.endIndex)])
        guard !server.isEmpty, !session.isEmpty else { return nil }
        return AgentHomeHighlight(server: server, session: session)
    }
}

extension AgentHomeHighlight {
    /// The Home row being opened: its server and the session's name, as `open_session` resolves them.
    struct Row: Equatable {
        let serverID: SavedServer.ID
        let session: String

        func matches(serverID: SavedServer.ID, session: String) -> Bool {
            self.serverID == serverID && self.session == session
        }
    }

    /// The row `open_session` opens, resolved as the tool resolves its names (`AgentNameMatch`): the server among
    /// `servers`, then the session in the first of `sessionTiers(server)` that has it, in the tool's order (the
    /// server's open sessions, then the sessions discovery found). Nil when a name is ambiguous or unknown: the
    /// tool opens nothing then, so no row is outlined.
    func row(servers: [SavedServer], sessionTiers: (SavedServer.ID) -> [[String]]) -> Row? {
        guard let resolved = AgentNameMatch.match(server, in: servers, name: \.displayName) else { return nil }
        for names in sessionTiers(resolved.id) {
            if let name = AgentNameMatch.match(session, in: names, name: \.self) {
                return Row(serverID: resolved.id, session: name)
            }
        }
        return nil
    }

    /// The running `open_session` call in `transcript` whose row Home outlines, the latest one.
    static func runningRecord(in transcript: [AgentTranscriptItem]) -> AgentToolRecord? {
        for item in transcript.reversed() {
            if case .tool(let record) = item, record.name == "open_session", record.status == .running { return record }
        }
        return nil
    }
}

private struct AgentHomeHighlightKey: EnvironmentKey {
    static let defaultValue: AgentHomeHighlight.Row? = nil
}

extension EnvironmentValues {
    /// The Home row the agent is opening, which shows "Opening…" in an outline; nil when it opens nothing.
    var agentHomeHighlight: AgentHomeHighlight.Row? {
        get { self[AgentHomeHighlightKey.self] }
        set { self[AgentHomeHighlightKey.self] = newValue }
    }
}

/// Hands Home the row the agent is opening, from the session's transcript as it changes.
private struct AgentHomeHighlightSource: ViewModifier {
    @ObservedObject var session: AgentSession
    let servers: [SavedServer]
    let sessionTiers: (SavedServer.ID) -> [[String]]

    func body(content: Content) -> some View {
        content.environment(
            \.agentHomeHighlight,
            AgentHomeHighlight.make(session.transcript)?.row(servers: servers, sessionTiers: sessionTiers)
        )
    }
}

extension View {
    /// Outlines the Home row `session` is opening (`AgentHomeHighlight.make`), resolved among `servers` and
    /// each server's session names (`AgentHomeHighlight.row`).
    func agentHomeHighlight(
        from session: AgentSession,
        servers: [SavedServer],
        sessionTiers: @escaping (SavedServer.ID) -> [[String]]
    ) -> some View {
        modifier(AgentHomeHighlightSource(session: session, servers: servers, sessionTiers: sessionTiers))
    }
}
