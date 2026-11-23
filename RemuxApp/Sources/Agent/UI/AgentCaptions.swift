import Foundation

/// What voice mode shows: the agent's latest line, what it heard from the user, and the last few tool calls.
struct AgentCaptions: Equatable {
    /// The agent's latest line with words in it. While its newest message is still an empty placeholder (a
    /// reply that has started streaming but has no text yet), the line before it stays, so the caption never
    /// flashes blank.
    let agentLine: String?
    /// The user's latest message with words in it, only while the agent has not answered it yet. An agent
    /// message without words hasn't answered it.
    let heardLine: String?
    /// The most recent tool calls, oldest first.
    let ticker: [TickerItem]

    /// A tool call in the ticker, and where it acts as the ticker names it (`AgentActionPhrase.target`).
    struct TickerItem: Equatable, Identifiable {
        let record: AgentToolRecord
        /// Nil for a call the terminal shows nothing for, or one that hasn't run yet (waiting for approval).
        let target: String?

        var id: String { record.id }
    }

    private static let tickerLimit = 3

    /// `actions` are the calls the router ran (`AgentActivityTracker.actions`), matched to the transcript's
    /// tool records by call id for their targets.
    static func make(_ transcript: [AgentTranscriptItem], actions: [AgentAction] = []) -> AgentCaptions {
        var agentLine: String?
        var agentIndex: Int?
        var heardLine: String?
        var userIndex: Int?
        var tools: [AgentToolRecord] = []
        // The voice screen speaks for the conversation since the last divider, not the one it carried on.
        for (index, item) in transcript.enumerated().reversed() {
            if case .divider = item { break }
            switch item {
            case .agent(_, let text, _) where agentLine == nil:
                if let line = trimmed(text) {
                    agentLine = line
                    agentIndex = index
                }
            case .user(_, let text) where heardLine == nil:
                if let line = trimmed(text) {
                    heardLine = line
                    userIndex = index
                }
            case .tool(let record) where tools.count < tickerLimit:
                tools.append(record)
            default:
                break
            }
        }
        if let userIndex, userIndex < (agentIndex ?? -1) { heardLine = nil }
        let ticker = tools.reversed().map { record in
            // The newest run of a call id the agent reused.
            let action = actions.last { $0.id == record.id }
            return TickerItem(record: record, target: action.map { AgentActionPhrase.target($0.target) })
        }
        return AgentCaptions(agentLine: agentLine, heardLine: heardLine, ticker: ticker)
    }

    private static func trimmed(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
