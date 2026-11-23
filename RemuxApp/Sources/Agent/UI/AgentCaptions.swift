import Foundation

/// What voice mode shows: the agent's latest line, what it heard from the user, and the last few tool calls.
struct AgentCaptions: Equatable {
    let agentLine: String?
    /// The user's latest message, only while the agent has not answered it yet.
    let heardLine: String?
    /// The most recent tool calls, oldest first.
    let ticker: [AgentToolRecord]

    private static let tickerLimit = 3

    static func make(_ transcript: [AgentTranscriptItem]) -> AgentCaptions {
        var agentIndex: Int?
        var userIndex: Int?
        var tools: [AgentToolRecord] = []
        for (index, item) in transcript.enumerated().reversed() {
            switch item {
            case .agent where agentIndex == nil: agentIndex = index
            case .user where userIndex == nil: userIndex = index
            case .tool(let record) where tools.count < tickerLimit: tools.append(record)
            default: break
            }
        }

        var agentLine: String?
        if let agentIndex, case .agent(_, let text, _) = transcript[agentIndex] {
            agentLine = trimmed(text)
        }
        var heardLine: String?
        if let userIndex, userIndex > (agentIndex ?? -1), case .user(_, let text) = transcript[userIndex] {
            heardLine = trimmed(text)
        }
        return AgentCaptions(agentLine: agentLine, heardLine: heardLine, ticker: tools.reversed())
    }

    private static func trimmed(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
