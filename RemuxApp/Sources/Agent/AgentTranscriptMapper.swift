import Foundation

/// One item of a backend's chat history, reduced to what the transcript shows.
struct AgentHistoryEntry: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case user(String)
        case agent(String, isFinal: Bool)
        case tool(callID: String, name: String)
    }

    let id: String
    let kind: Kind
}

enum AgentTranscriptMapper {
    /// Maps history entries to transcript items in order.
    ///
    /// A tool item uses the call ID as its ID, the same ID `AgentSession` gives the record it
    /// creates when the call reaches the tool handler, so the session's upsert merges the two.
    /// A tool without a known status is `.running`; without a summary its summary is empty.
    static func map(
        _ entries: [AgentHistoryEntry],
        toolStatuses: [String: AgentToolStatus],
        toolSummaries: [String: String]
    ) -> [AgentTranscriptItem] {
        entries.map { entry in
            switch entry.kind {
            case .user(let text):
                return .user(id: entry.id, text: text)
            case .agent(let text, let isFinal):
                return .agent(id: entry.id, text: text, isFinal: isFinal)
            case .tool(let callID, let name):
                return .tool(AgentToolRecord(
                    id: callID,
                    name: name,
                    summary: toolSummaries[callID] ?? "",
                    status: toolStatuses[callID] ?? .running))
            }
        }
    }
}
