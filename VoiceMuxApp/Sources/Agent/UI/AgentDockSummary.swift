import Foundation

/// What the docked agent bar shows: an optional caption (tool state) and one line of text.
struct AgentDockSummary: Equatable {
    let caption: String?
    let line: String
    /// The call waiting for approval that tapping the bar goes to ("Tap to review"), nil otherwise.
    var reviewTargetID: String? = nil

    /// What the approval queue says about the transcript's calls awaiting approval.
    struct Approvals: Equatable {
        /// The request the user is asked about first (`AgentApprovalCoordinator.reviewRequest`), the same one the
        /// terminal highlights. Only it reads "Tap to review".
        var reviewTargetID: String?
        /// Approved calls running now; their records still await approval until they are answered.
        var running: Set<String> = []
    }

    private static let summaryLimit = 60
    private static let recentWindow = 3

    static func make(
        phase: AgentPhase,
        activity: AgentActivity,
        transcript: [AgentTranscriptItem],
        approvals: Approvals = Approvals(),
        actions: [AgentAction] = []
    ) -> AgentDockSummary {
        // A call named in plain words, with its target once it has run (`actions`, matched by call id).
        func title(_ record: AgentToolRecord) -> String {
            AgentActionPhrase.title(tool: record.name, action: actions.last { $0.id == record.id })
        }
        func doing(_ record: AgentToolRecord) -> String {
            AgentActionPhrase.progressive(tool: record.name, action: actions.last { $0.id == record.id })
        }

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
        if let id = approvals.reviewTargetID {
            for case .tool(let record) in transcript where record.id == id && record.status == .awaitingApproval {
                return AgentDockSummary(caption: "\(title(record)) · needs approval", line: "Tap to review", reviewTargetID: record.id)
            }
        }
        // Then an approved call that is running: it no longer needs the user.
        for case .tool(let record) in transcript.reversed()
        where record.status == .awaitingApproval && approvals.running.contains(record.id) {
            return AgentDockSummary(caption: doing(record), line: lastAgentLine(transcript) ?? "Working…")
        }

        if case .tool(let record)? = transcript.last {
            switch record.status {
            case .running:
                return AgentDockSummary(caption: doing(record), line: lastAgentLine(transcript) ?? "Working…")
            case .awaitingApproval:
                break
            case .failed:
                return AgentDockSummary(caption: "\(title(record)) · failed", line: generalLine(activity, transcript))
            case .denied:
                return AgentDockSummary(caption: "\(title(record)) · denied", line: generalLine(activity, transcript))
            case .done:
                break
            }
        }

        var caption: String?
        for item in transcript.suffix(recentWindow).reversed() {
            if case .tool(let record) = item, record.status == .done {
                let summary = firstLine(record.summary)
                caption = summary.isEmpty ? title(record) : "\(title(record)) · \(truncated(summary))"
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
            case .user, .divider:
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
