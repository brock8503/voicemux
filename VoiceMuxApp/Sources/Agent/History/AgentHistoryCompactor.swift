import Foundation

/// Writes a summary of older history, a chunk at a time, given the summary so far.
protocol AgentHistorySummarizing: Sendable {
    func summarize(previousSummary: String?, conversation: String) async throws -> String
}

/// Compacts `AgentHistory` as a coding agent's harness compacts its context (modelled on pi's compaction): recent
/// turns stay verbatim, and once the history not yet summarized passes `threshold` tokens, everything before a cut
/// point is folded into the running summary. Tokens are estimated as characters / 4.
enum AgentHistoryCompactor {
    struct Budget: Equatable, Sendable {
        /// Recent turns kept verbatim, at most.
        var keepRecent = 1200
        /// The history after the summary that starts a compaction.
        var threshold = 2400
        /// The turns given to the summarizer at once, with the summary so far: the on-device model's window is small.
        var chunk = 2000
        /// A turn's text is cut to this many characters when serialized.
        var turnCharacters = 2000
    }

    enum Outcome: String, Sendable {
        case compacted, notNeeded, unavailable, failed
    }

    // MARK: Cut point

    /// The index of the first turn kept verbatim, cutting `turns` so that at most `keepRecent` tokens are kept:
    /// at a user turn, so a user's request stays with what answered it, or, when the newest user span alone is over
    /// the budget, at an agent turn inside it. A tool call is one turn with its outcome, so a cut never parts them.
    /// `turns.count` keeps nothing.
    static func cutIndex(_ turns: [AgentHistoryTurn], keepRecent: Int) -> Int {
        var kept = 0
        var withinBudget = turns.count
        for index in turns.indices.reversed() {
            kept += AgentHistoryText.tokens(AgentHistoryText.serialize([turns[index]]))
            guard kept <= keepRecent else { break }
            withinBudget = index
        }
        let window = turns[withinBudget...]
        if let user = window.firstIndex(where: { $0.kind == .user }) { return user }
        if let agent = window.firstIndex(where: { $0.kind == .agent }) { return agent }
        return turns.count
    }

    // MARK: Serialization

    /// Chunks of serialized turns, each at most `tokens` tokens unless one turn alone is more.
    static func chunks(_ turns: [AgentHistoryTurn], tokens limit: Int, turnCharacters: Int) -> [String] {
        var chunks: [String] = []
        var current: [String] = []
        var size = 0
        for turn in turns {
            let line = AgentHistoryText.serialize([turn], turnCharacters: turnCharacters)
            if size + AgentHistoryText.tokens(line) > limit, !current.isEmpty {
                chunks.append(current.joined(separator: "\n"))
                current = []
                size = 0
            }
            current.append(line)
            size += AgentHistoryText.tokens(line)
        }
        if !current.isEmpty { chunks.append(current.joined(separator: "\n")) }
        return chunks
    }

    // MARK: Compaction

    /// The history with everything before the cut folded into its summary, or as it was when it needs no compaction
    /// or the summarizer is missing or fails. Turns stay stored after they are summarized, for `recall_history`,
    /// until their retention ends.
    static func compact(
        _ history: AgentHistory,
        summarizer: (any AgentHistorySummarizing)?,
        now: Date,
        budget: Budget = Budget()
    ) async -> (AgentHistory, Outcome) {
        let turns = history.turns
        let start = history.summarizedEnd
        let pending = Array(turns[start...])
        let pendingTokens = AgentHistoryText.tokens(AgentHistoryText.serialize(pending))
        guard pendingTokens > budget.threshold else { return (history, .notNeeded) }
        let cut = start + cutIndex(pending, keepRecent: budget.keepRecent)
        guard cut > start else { return (history, .notNeeded) }
        guard let summarizer else { return (history, .unavailable) }

        let folded = Array(turns[start..<cut])
        var summary = history.compaction?.summary
        do {
            for chunk in chunks(folded, tokens: budget.chunk, turnCharacters: budget.turnCharacters) {
                summary = try await summarizer.summarize(previousSummary: summary, conversation: chunk)
            }
        } catch {
            return (history, .failed)
        }
        let touched = touchedList(previous: history.compaction?.summary, folded: folded, in: history)
        var compacted = history
        compacted.compaction = AgentHistoryCompaction(
            summary: withTouched(summary ?? "", touched),
            firstKeptTurnID: cut < turns.count ? turns[cut].id : nil,
            updatedAt: now,
            newestCoveredAt: folded.map(\.time).max() ?? now,
            coveredTurnCount: (history.compaction?.coveredTurnCount ?? 0) + folded.count
        )
        return (compacted, .compacted)
    }

    // MARK: Touched

    /// The servers, sessions, windows and panes the summarized turns were in or acted on, with the summary's earlier
    /// list, in place of pi's file lists. Built here, not by the model, so it is exact.
    static func touchedList(previous: String?, folded: [AgentHistoryTurn], in history: AgentHistory) -> [String] {
        var touched = previous.map(touchedLines) ?? []
        let ids = Set(folded.map(\.id))
        for conversation in history.conversations where conversation.turns.contains(where: { ids.contains($0.id) }) {
            if let server = conversation.server { touched.append("server \(server)") }
            if let session = conversation.session { touched.append("session \(session)") }
        }
        touched += folded.flatMap(\.targets)
        var seen: Set<String> = []
        return touched.filter { seen.insert($0).inserted }
    }

    static func touchedLines(_ summary: String) -> [String] {
        guard let open = summary.range(of: "<touched>"),
              let close = summary.range(of: "</touched>", range: open.upperBound..<summary.endIndex) else { return [] }
        return summary[open.upperBound..<close.lowerBound].split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// `summary` without any `<touched>` list the model wrote, ending with `touched`'s.
    static func withTouched(_ summary: String, _ touched: [String]) -> String {
        var body = summary
        if let open = body.range(of: "<touched>") { body = String(body[..<open.lowerBound]) }
        body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !touched.isEmpty else { return body }
        return body + "\n\n<touched>\n" + touched.joined(separator: "\n") + "\n</touched>"
    }
}
