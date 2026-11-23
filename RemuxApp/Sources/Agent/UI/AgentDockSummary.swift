import Foundation

/// What the docked agent bar shows: an optional caption (tool state) and one line of text.
struct AgentDockSummary: Equatable {
    let caption: String?
    let line: String

    private static let summaryLimit = 60
    private static let recentWindow = 3

    static func make(phase: AgentPhase, activity: AgentActivity, transcript: [AgentTranscriptItem]) -> AgentDockSummary {
        switch phase {
        case .connecting:
            return AgentDockSummary(caption: nil, line: "Connecting…")
        case .failed(let message):
            return AgentDockSummary(caption: nil, line: message)
        case .ended(let reason):
            return AgentDockSummary(caption: nil, line: reason ?? "Conversation ended")
        case .idle, .live:
            break
        }

        if case .tool(let record)? = transcript.last {
            switch record.status {
            case .running:
                return AgentDockSummary(caption: "\(record.name) · running", line: lastAgentLine(transcript) ?? "Working…")
            case .awaitingApproval:
                return AgentDockSummary(caption: "\(record.name) · needs approval", line: "Tap to review")
            default:
                break
            }
        }

        var caption: String?
        for item in transcript.suffix(recentWindow).reversed() {
            if case .tool(let record) = item, record.status == .done {
                caption = "\(record.name) · \(truncated(record.summary))"
                break
            }
        }
        return AgentDockSummary(caption: caption, line: lastAgentLine(transcript) ?? activityText(activity))
    }

    private static func lastAgentLine(_ transcript: [AgentTranscriptItem]) -> String? {
        for item in transcript.reversed() {
            if case .agent(_, let text, _) = item {
                let first = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
                let trimmed = first.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
        }
        return nil
    }

    private static func truncated(_ text: String) -> String {
        guard text.count > summaryLimit else { return text }
        return String(text.prefix(summaryLimit - 1)) + "…"
    }

    private static func activityText(_ activity: AgentActivity) -> String {
        switch activity {
        case .listening: return "Listening"
        case .thinking: return "Thinking…"
        case .speaking: return "Speaking"
        }
    }
}
