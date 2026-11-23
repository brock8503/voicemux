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

    init(_ record: AgentToolRecord) {
        title = record.name
        let lines = record.summary
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        summaryLines = Array(lines.prefix(Self.maxSummaryLines))
        isTruncated = lines.count > Self.maxSummaryLines
        switch record.status {
        case .running: (statusLabel, statusRole) = ("running…", .running)
        case .done: (statusLabel, statusRole) = ("done", .done)
        case .failed: (statusLabel, statusRole) = ("failed", .failed)
        case .awaitingApproval: (statusLabel, statusRole) = ("needs approval", .approval)
        case .denied: (statusLabel, statusRole) = ("denied", .denied)
        }
    }
}
