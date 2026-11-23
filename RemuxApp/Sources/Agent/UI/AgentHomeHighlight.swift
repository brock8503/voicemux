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
    /// Whether a Home row for `session` on the server named `server` is the one being opened. Names match
    /// without regard to case, as `open_session` resolves them.
    func matches(server: String, session: String) -> Bool {
        self.server.caseInsensitiveCompare(server) == .orderedSame
            && self.session.caseInsensitiveCompare(session) == .orderedSame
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
    static let defaultValue: AgentHomeHighlight? = nil
}

extension EnvironmentValues {
    /// The Home row the agent is opening, which shows "Opening…" in an outline; nil when it opens nothing.
    var agentHomeHighlight: AgentHomeHighlight? {
        get { self[AgentHomeHighlightKey.self] }
        set { self[AgentHomeHighlightKey.self] = newValue }
    }
}

/// Hands Home the row the agent is opening, from the session's transcript as it changes.
private struct AgentHomeHighlightSource: ViewModifier {
    @ObservedObject var session: AgentSession

    func body(content: Content) -> some View {
        content.environment(\.agentHomeHighlight, AgentHomeHighlight.make(session.transcript))
    }
}

extension View {
    /// Outlines the Home row `session` is opening (`AgentHomeHighlight.make`).
    func agentHomeHighlight(from session: AgentSession) -> some View {
        modifier(AgentHomeHighlightSource(session: session))
    }
}
