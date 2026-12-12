import XCTest
@testable import VoiceMux

/// pi-style compaction of the agent's history: where it cuts, what the summarizer is given, and what happens without
/// one.
final class AgentHistoryCompactorTests: XCTestCase {
    private typealias Compactor = AgentHistoryCompactor

    /// Answers each call with "summary N" and records what it was given.
    private final class Recorder: AgentHistorySummarizing, @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [(previous: String?, conversation: String)] = []
        var failing = false

        var received: [(previous: String?, conversation: String)] { lock.withLock { calls } }

        func summarize(previousSummary: String?, conversation: String) async throws -> String {
            try lock.withLock {
                if failing { throw CancellationError() }
                calls.append((previousSummary, conversation))
                return "summary \(calls.count)"
            }
        }
    }

    private let start = Date(timeIntervalSince1970: 1_000_000)

    /// A turn of about `tokens` tokens once serialized.
    private func turn(_ kind: AgentHistoryTurn.Kind, _ index: Int, tokens: Int = 100) -> AgentHistoryTurn {
        let text = "\(kind.rawValue)\(index) " + String(repeating: "x", count: max(0, tokens * 4 - 20))
        return AgentHistoryTurn(
            id: "c:\(index)", kind: kind, text: kind == .tool ? "close_window" : text,
            targets: kind == .tool ? ["window \(index)"] : [], outcome: kind == .tool ? "done" : nil,
            time: start.addingTimeInterval(Double(index))
        )
    }

    private func history(_ turns: [AgentHistoryTurn], session: String = "main") -> AgentHistory {
        AgentHistory(conversations: [
            AgentHistoryConversation(id: UUID(), startedAt: start, server: "mac-mini", session: session, turns: turns)
        ])
    }

    // MARK: Cut point

    func testTheCutIsAtAUserTurnWithinTheBudget() {
        let turns = (0..<10).map { turn($0.isMultiple(of: 2) ? .user : .agent, $0) }
        // About 100 tokens each: 450 tokens keeps turns 6 to 9, starting at user turn 6.
        XCTAssertEqual(Compactor.cutIndex(turns, keepRecent: 450), 6)
        // 350 tokens reach back only to agent turn 7: the cut moves forward to user turn 8.
        XCTAssertEqual(Compactor.cutIndex(turns, keepRecent: 350), 8)
    }

    func testAUserSpanOverTheBudgetIsSplitAtAnAgentTurn() {
        let turns = [turn(.user, 0)] + (1..<8).map { turn(.agent, $0) }
        XCTAssertEqual(Compactor.cutIndex(turns, keepRecent: 250), 6)
    }

    func testAToolCallIsNeverACutPoint() {
        let turns = [turn(.user, 0), turn(.agent, 1), turn(.tool, 2, tokens: 10), turn(.tool, 3, tokens: 10),
                     turn(.agent, 4)]
        // The budget reaches back to the first tool call; the cut moves to the agent turn after the calls.
        XCTAssertEqual(Compactor.cutIndex(turns, keepRecent: 125), 4)
    }

    func testNothingFitsKeepsNothing() {
        XCTAssertEqual(Compactor.cutIndex([turn(.user, 0, tokens: 500)], keepRecent: 100), 1)
    }

    // MARK: Serialization

    func testTurnsAreSerializedAsARecord() {
        let turns = [
            AgentHistoryTurn(id: "1", kind: .user, text: "close logs", time: start),
            AgentHistoryTurn(
                id: "2", kind: .tool, text: "close_window", targets: ["window logs"], outcome: "denied", time: start
            ),
            AgentHistoryTurn(id: "3", kind: .agent, text: String(repeating: "y", count: 12), time: start)
        ]
        XCTAssertEqual(AgentHistoryText.serialize(turns, turnCharacters: 10), """
            [User]: close logs
            [Agent tool calls]: close_window(window logs) → denied
            [Agent]: yyyyyyyyyy [2 more characters]
            """)
    }

    // MARK: Compaction

    func testHistoryUnderTheThresholdIsLeftAlone() async {
        let recorder = Recorder()
        let small = history((0..<4).map { turn(.user, $0) })
        let (result, outcome) = await Compactor.compact(small, summarizer: recorder, now: start)
        XCTAssertEqual(outcome, .notNeeded)
        XCTAssertEqual(result, small)
        XCTAssertTrue(recorder.received.isEmpty)
    }

    func testCompactionSummarizesBeforeTheCutInChunksWithTheSummarySoFar() async {
        let recorder = Recorder()
        let turns = (0..<40).map { turn($0.isMultiple(of: 2) ? .user : .agent, $0) }
        let budget = Compactor.Budget(keepRecent: 1200, threshold: 2400, chunk: 1000)
        let (result, outcome) = await Compactor.compact(
            history(turns), summarizer: recorder, now: start, budget: budget
        )

        XCTAssertEqual(outcome, .compacted)
        // 40 turns of 100 tokens; 1200 keeps 12 of them, from user turn 28.
        let compaction = result.compaction
        XCTAssertEqual(compaction?.firstKeptTurnID, "c:28")
        XCTAssertEqual(compaction?.coveredTurnCount, 28)
        XCTAssertEqual(compaction?.newestCoveredAt, start.addingTimeInterval(27))
        XCTAssertEqual(result.turns, turns, "summarized turns stay stored for recall")
        // 28 turns in chunks of about 1000 tokens, each given the summary so far.
        let received = recorder.received
        XCTAssertEqual(received.map(\.previous), [nil] + (1..<received.count).map { "summary \($0)" })
        XCTAssertTrue(received.first?.conversation.hasPrefix("[User]: user0 ") == true)
        XCTAssertTrue(received.last?.conversation.contains("[Agent]: agent27 ") == true)
        XCTAssertFalse(received.contains { $0.conversation.contains("user28 ") }, "a kept turn was summarized")
        XCTAssertTrue(compaction?.summary.hasPrefix("summary \(received.count)") == true)
        XCTAssertTrue(compaction?.summary.contains("<touched>\nserver mac-mini\nsession main\n</touched>") == true,
                      compaction?.summary ?? "")
    }

    /// A second compaction starts where the first kept turns, and is given the first's summary.
    func testCompactionsAccumulate() async {
        let recorder = Recorder()
        let first = (0..<40).map { turn($0.isMultiple(of: 2) ? .user : .agent, $0) }
        let (once, _) = await Compactor.compact(history(first), summarizer: recorder, now: start)
        let calls = recorder.received.count
        var grown = once
        grown.conversations.append(AgentHistoryConversation(
            id: UUID(), startedAt: start, server: "mac-mini", session: "logs",
            turns: (40..<70).map { turn($0.isMultiple(of: 2) ? .user : .agent, $0) }
        ))

        let (twice, outcome) = await Compactor.compact(grown, summarizer: recorder, now: start)

        XCTAssertEqual(outcome, .compacted)
        let second = Array(recorder.received.dropFirst(calls))
        let previous = second.first?.previous ?? "nil"
        XCTAssertTrue(previous.hasPrefix("summary \(calls)"), previous)
        XCTAssertTrue(second.first?.conversation.hasPrefix("[User]: user28 ") == true)
        XCTAssertEqual(twice.compaction?.firstKeptTurnID, "c:58")
        XCTAssertEqual(twice.compaction?.coveredTurnCount, 58)
        let touched = Compactor.touchedLines(twice.compaction?.summary ?? "")
        XCTAssertEqual(touched, ["server mac-mini", "session main", "session logs"])
    }

    func testWithoutASummarizerOrWhenItFailsNothingChanges() async {
        let turns = (0..<40).map { turn($0.isMultiple(of: 2) ? .user : .agent, $0) }
        let (unchanged, unavailable) = await Compactor.compact(history(turns), summarizer: nil, now: start)
        XCTAssertEqual(unavailable, .unavailable)
        XCTAssertEqual(unchanged, history(turns).withSameIDs(as: unchanged))

        let recorder = Recorder()
        recorder.failing = true
        let original = history(turns)
        let (kept, failed) = await Compactor.compact(original, summarizer: recorder, now: start)
        XCTAssertEqual(failed, .failed)
        XCTAssertEqual(kept, original)
    }

    func testTheTouchedListComesFromTheTurnsNotTheModel() {
        let written = "## Goal\nship it\n<touched>\nmade up\n</touched>"
        let summary = Compactor.withTouched(written, ["session main", "pane %3"])
        XCTAssertEqual(summary, "## Goal\nship it\n\n<touched>\nsession main\npane %3\n</touched>")
        XCTAssertEqual(Compactor.touchedLines(summary), ["session main", "pane %3"])
    }
}

private extension AgentHistory {
    /// This history with `other`'s conversation ids, for comparing two built from the same turns.
    func withSameIDs(as other: AgentHistory) -> AgentHistory {
        var copy = self
        copy.conversations = zip(conversations, other.conversations).map { mine, theirs in
            AgentHistoryConversation(
                id: theirs.id, startedAt: mine.startedAt, server: mine.server, session: mine.session, turns: mine.turns
            )
        }
        return copy
    }
}
