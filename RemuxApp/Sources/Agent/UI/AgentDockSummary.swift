import Foundation

/// What the docked agent bar shows: an optional caption (tool state) and one line of text.
struct AgentDockSummary: Equatable {
    let caption: String?
    let line: String
    /// The call waiting for approval that tapping the bar goes to ("Tap to review"), nil otherwise.
    var reviewTargetID: String? = nil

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

        // A call waiting for approval outranks everything said after it: nothing goes on until it is answered.
        for case .tool(let record) in transcript.reversed() where record.status == .awaitingApproval {
            return AgentDockSummary(caption: "\(record.name) · needs approval", line: "Tap to review", reviewTargetID: record.id)
        }

        if case .tool(let record)? = transcript.last {
            switch record.status {
            case .running:
                return AgentDockSummary(caption: "\(record.name) · running", line: lastAgentLine(transcript) ?? "Working…")
            case .awaitingApproval:
                break
            case .failed:
                return AgentDockSummary(caption: "\(record.name) · failed", line: generalLine(activity, transcript))
            case .denied:
                return AgentDockSummary(caption: "\(record.name) · denied", line: generalLine(activity, transcript))
            case .done:
                break
            }
        }

        var caption: String?
        for item in transcript.suffix(recentWindow).reversed() {
            if case .tool(let record) = item, record.status == .done {
                let summary = firstLine(record.summary)
                caption = summary.isEmpty ? record.name : "\(record.name) · \(truncated(summary))"
                break
            }
        }
        return AgentDockSummary(caption: caption, line: generalLine(activity, transcript))
    }

    private static func generalLine(_ activity: AgentActivity, _ transcript: [AgentTranscriptItem]) -> String {
        lastAgentLine(transcript) ?? activityText(activity)
    }

    /// The first line of the agent's latest text since the user last spoke; a user message after it means the
    /// agent hasn't answered yet.
    private static func lastAgentLine(_ transcript: [AgentTranscriptItem]) -> String? {
        for item in transcript.reversed() {
            switch item {
            case .agent(_, let text, _):
                let line = firstLine(text)
                return line.isEmpty ? nil : line
            case .user:
                return nil
            case .tool:
                continue
            }
        }
        return nil
    }

    private static func firstLine(_ text: String) -> String {
        let first = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        return first.trimmingCharacters(in: .whitespacesAndNewlines)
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
