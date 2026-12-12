import Foundation

/// What the agent remembers of earlier conversations, kept on the phone (`AgentHistoryStore`): the turns of each
/// conversation that ended, scrubbed of secrets, and a running summary of the older ones (`AgentHistoryCompaction`).
/// Turns are kept for `retention`; the summary as long as the newest turn it covers is that recent.
struct AgentHistory: Codable, Equatable, Sendable {
    static let retention: TimeInterval = 7 * 24 * 60 * 60

    var conversations: [AgentHistoryConversation] = []
    var compaction: AgentHistoryCompaction?

    var isEmpty: Bool { conversations.isEmpty && compaction == nil }

    /// Every kept turn, oldest first.
    var turns: [AgentHistoryTurn] { conversations.flatMap(\.turns) }

    /// The index in `turns` of the first turn the summary doesn't cover: its kept boundary, else (it kept none) the
    /// first turn newer than it covers. Without a summary, the first turn.
    var summarizedEnd: Int {
        guard let compaction else { return 0 }
        let turns = turns
        let newer = turns.firstIndex { $0.time > compaction.newestCoveredAt } ?? turns.count
        guard let first = compaction.firstKeptTurnID else { return newer }
        return turns.firstIndex { $0.id == first } ?? newer
    }

    /// Without the turns older than `retention`, and the conversations left empty; without the summary once the
    /// newest turn it covers is older than that.
    func pruned(now: Date) -> AgentHistory {
        let cutoff = now.addingTimeInterval(-Self.retention)
        var pruned = self
        pruned.conversations = conversations.compactMap { conversation in
            var kept = conversation
            kept.turns = conversation.turns.filter { $0.time >= cutoff }
            return kept.turns.isEmpty ? nil : kept
        }
        if let compaction, compaction.newestCoveredAt < cutoff { pruned.compaction = nil }
        return pruned
    }
}

/// One conversation that ended: where it started and what was said and done in it.
struct AgentHistoryConversation: Codable, Equatable, Sendable {
    let id: UUID
    let startedAt: Date
    /// The server and session on screen when it started, nil on Home.
    let server: String?
    let session: String?
    var turns: [AgentHistoryTurn]
}

/// A user or agent turn, or a tool call by its name, the panes, windows, sessions or servers it named, and how it
/// ended. Never a call's other arguments (text typed, a command) or its result.
struct AgentHistoryTurn: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case user, agent, tool }

    /// Unique across conversations: the conversation's id and the transcript item's.
    let id: String
    let kind: Kind
    /// What was said, or a tool's name.
    let text: String
    var targets: [String] = []
    /// A tool call's outcome: done, failed or denied.
    var outcome: String?
    let time: Date
}

/// The summary of every turn before `firstKeptTurnID`, built a chunk at a time with the previous summary as context.
struct AgentHistoryCompaction: Codable, Equatable, Sendable {
    let summary: String
    /// The oldest turn the summary doesn't cover; nil when it covers every turn kept when it was made.
    let firstKeptTurnID: String?
    let updatedAt: Date
    /// The newest turn the summary covers: once that is older than `AgentHistory.retention`, the summary goes.
    let newestCoveredAt: Date
    let coveredTurnCount: Int
}

extension AgentHistoryConversation {
    /// The conversation as the transcript ended it: the user's turns, the agent's final ones, and every tool call
    /// that ran, each scrubbed with `redactor`. `times` gives when each item first arrived (by item id); an item
    /// without one is stamped `endedAt`. `targets` gives each tool call's targets, by record id.
    init?(
        id: UUID = UUID(),
        transcript: [AgentTranscriptItem],
        startedAt: Date,
        endedAt: Date,
        server: String?,
        session: String?,
        times: [String: Date],
        targets: [String: [String]],
        redactor: any AgentOutputRedacting = AgentSecretRedactor()
    ) {
        let turns = transcript.compactMap { item -> AgentHistoryTurn? in
            let turnID = "\(id.uuidString):\(item.id)"
            let time = times[item.id] ?? endedAt
            switch item {
            case .user(_, let text):
                let scrubbed = redactor.scrub(text).trimmingCharacters(in: .whitespacesAndNewlines)
                return scrubbed.isEmpty ? nil : AgentHistoryTurn(id: turnID, kind: .user, text: scrubbed, time: time)
            case .agent(_, let text, let isFinal):
                let scrubbed = redactor.scrub(text).trimmingCharacters(in: .whitespacesAndNewlines)
                guard isFinal, !scrubbed.isEmpty else { return nil }
                return AgentHistoryTurn(id: turnID, kind: .agent, text: scrubbed, time: time)
            case .tool(let record):
                guard let outcome = Self.outcome(record.status) else { return nil }
                return AgentHistoryTurn(
                    id: turnID, kind: .tool, text: record.name,
                    targets: (targets[record.id] ?? []).map(redactor.scrub), outcome: outcome, time: time
                )
            case .divider:
                return nil
            }
        }
        guard !turns.isEmpty else { return nil }
        self.init(
            id: id, startedAt: startedAt, server: server.map(redactor.scrub), session: session.map(redactor.scrub),
            turns: turns
        )
    }

    private static func outcome(_ status: AgentToolStatus) -> String? {
        switch status {
        case .done: "done"
        case .failed: "failed"
        case .denied: "denied"
        case .running, .awaitingApproval: nil
        }
    }

    /// The pane, window, session and server a tool call names, as "pane %3": its arguments' other values are left out.
    static func targets(ofArguments arguments: Data) -> [String] {
        guard let object = try? JSONSerialization.jsonObject(with: arguments) as? [String: Any] else { return [] }
        return ["server", "session", "window", "pane"].compactMap { key in
            switch object[key] {
            case let text as String where !text.isEmpty: "\(key) \(text)"
            case let number as NSNumber: "\(key) \(number)"
            default: nil
            }
        }
    }
}
