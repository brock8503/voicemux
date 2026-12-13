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

    static let unansweredLine = "The agent hasn't answered. Open to try again."
    private static let summaryLimit = 60
    private static let recentWindow = 3

    static func make(
        phase: AgentPhase,
        activity: AgentActivity,
        transcript: [AgentTranscriptItem],
        approvals: Approvals = Approvals(),
        actions: [AgentAction] = [],
        isUnanswered: Bool = false
    ) -> AgentDockSummary {
        if let summary = phaseSummary(phase) { return summary }
        // A message the agent never answered (`AgentReplyWatchdog`): the drawer has Try Again.
        if isUnanswered { return AgentDockSummary(caption: nil, line: unansweredLine) }
        let names = Names(actions: actions)
        if let summary = approvalSummary(transcript, approvals: approvals, names: names) { return summary }
        if case .tool(let record)? = transcript.last,
           let summary = lastCallSummary(record, activity: activity, transcript: transcript, names: names) {
            return summary
        }
        return AgentDockSummary(
            caption: recentCaption(transcript, names: names), line: generalLine(activity, transcript)
        )
    }

    /// A call named in plain words, with its target once it has run (`actions`, matched by call id).
    private struct Names {
        let actions: [AgentAction]

        func title(_ record: AgentToolRecord) -> String {
            AgentActionPhrase.title(tool: record.name, action: actions.last { $0.id == record.id })
        }

        func doing(_ record: AgentToolRecord) -> String {
            AgentActionPhrase.progressive(tool: record.name, action: actions.last { $0.id == record.id })
        }
    }

    /// The bar before and after a conversation: connecting, failed or ended. Nil while idle or live.
    private static func phaseSummary(_ phase: AgentPhase) -> AgentDockSummary? {
        switch phase {
        case .connecting: AgentDockSummary(caption: nil, line: "Connecting…")
        case .failed(let message): AgentDockSummary(caption: nil, line: message)
        case .ended(let reason): AgentDockSummary(caption: nil, line: reason ?? "Conversation ended")
        case .idle, .live: nil
        }
    }

    /// A call waiting for approval outranks everything said after it: nothing goes on until it is answered. Then an
    /// approved call that is running: it no longer needs the user.
    private static func approvalSummary(
        _ transcript: [AgentTranscriptItem], approvals: Approvals, names: Names
    ) -> AgentDockSummary? {
        if let id = approvals.reviewTargetID {
            for case .tool(let record) in transcript where record.id == id && record.status == .awaitingApproval {
                let caption = "\(names.title(record)) · needs approval"
                return AgentDockSummary(caption: caption, line: "Tap to review", reviewTargetID: record.id)
            }
        }
        for case .tool(let record) in transcript.reversed()
        where record.status == .awaitingApproval && approvals.running.contains(record.id) {
            return AgentDockSummary(caption: names.doing(record), line: lastAgentLine(transcript) ?? "Working…")
        }
        return nil
    }

    /// The transcript's last call, when it is running, failed or was denied.
    private static func lastCallSummary(
        _ record: AgentToolRecord, activity: AgentActivity, transcript: [AgentTranscriptItem], names: Names
    ) -> AgentDockSummary? {
        switch record.status {
        case .running:
            return AgentDockSummary(caption: names.doing(record), line: lastAgentLine(transcript) ?? "Working…")
        case .failed:
            return AgentDockSummary(caption: "\(names.title(record)) · failed", line: generalLine(activity, transcript))
        case .denied:
            return AgentDockSummary(caption: "\(names.title(record)) · denied", line: generalLine(activity, transcript))
        case .awaitingApproval, .done:
            return nil
        }
    }

    /// The latest call to finish among the last few items, with the first line of its result.
    private static func recentCaption(_ transcript: [AgentTranscriptItem], names: Names) -> String? {
        for item in transcript.suffix(recentWindow).reversed() {
            if case .tool(let record) = item, record.status == .done {
                let summary = firstLine(record.summary)
                return summary.isEmpty ? names.title(record) : "\(names.title(record)) · \(truncated(summary))"
            }
        }
        return nil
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
