import Foundation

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
