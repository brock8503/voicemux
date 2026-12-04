import Foundation

/// Presentation model for one tool card in the expanded transcript.
struct AgentToolCardModel: Equatable {
    enum StatusRole: Equatable { case running, done, failed, approval, denied }

    static let maxSummaryLines = 3

    let title: String
    let summaryLines: [String]
    let isTruncated: Bool
    let statusLabel: String
    let statusRole: StatusRole

    /// `action` is the call as it ran (`AgentActivityTracker`), which names its target; nil before it runs.
    init(_ record: AgentToolRecord, action: AgentAction? = nil) {
        title = AgentActionPhrase.title(tool: record.name, action: action)
        let lines = record.summary
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        summaryLines = Array(lines.prefix(Self.maxSummaryLines))
        isTruncated = lines.count > Self.maxSummaryLines
        switch record.status {
        // Opening a session is connecting to it, which can take a while (a sign-in to fix, a slow server).
        case .running: (statusLabel, statusRole) = (record.name == "open_session" ? "connecting" : "running…", .running)
        case .done: (statusLabel, statusRole) = ("done", .done)
        case .failed: (statusLabel, statusRole) = ("failed", .failed)
        case .awaitingApproval: (statusLabel, statusRole) = ("needs approval", .approval)
        case .denied: (statusLabel, statusRole) = ("denied", .denied)
        }
    }
}
