import XCTest
@testable import VoiceMux

/// The agent's conversation history on the phone: what a finished transcript keeps, scrubbing, the file and its
/// 7-day retention.
@MainActor final class AgentHistoryStoreTests: XCTestCase {
    private var directory: URL!
    private final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_800_000_000) }
    private let time = Clock()
    private var clock: Date {
        get { time.now }
        set { time.now = newValue }
    }
    private let day: TimeInterval = 24 * 60 * 60

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func store() -> AgentHistoryStore {
        AgentHistoryStore(directory: directory, now: { [time] in time.now })
    }

    private func turn(_ id: String, _ text: String, time: Date) -> AgentHistoryTurn {
        AgentHistoryTurn(id: id, kind: .user, text: text, time: time)
    }

    private func conversation(_ turns: [AgentHistoryTurn]) -> AgentHistoryConversation {
        AgentHistoryConversation(
            id: UUID(), startedAt: turns[0].time, server: "mac-mini", session: "main", turns: turns
        )
    }

    // MARK: From a transcript

    func testAFinishedTranscriptKeepsTurnsAndToolCallsByNameAndTarget() throws {
        let id = UUID()
        let items: [AgentTranscriptItem] = [
            .user(id: "u1", text: "deploy the api"),
            .agent(id: "a0", text: "Let me", isFinal: false),
            .agent(id: "a1", text: "Running it in pane %3.", isFinal: true),
            .tool(AgentToolRecord(id: "t1", name: "run_command", summary: "command: \"make deploy\"", status: .done)),
            .tool(AgentToolRecord(id: "t2", name: "close_window", summary: "", status: .denied)),
            .tool(AgentToolRecord(id: "t3", name: "send_keys", summary: "", status: .awaitingApproval)),
            .divider(id: "d1", text: "Switched to voice")
        ]
        let time = Date(timeIntervalSince1970: 100)
        let kept = try XCTUnwrap(AgentHistoryConversation(
            id: id, transcript: items, startedAt: time, endedAt: time.addingTimeInterval(60), server: "mac-mini",
            session: "main", times: ["u1": time, "a1": time.addingTimeInterval(5)],
            targets: ["t1": ["pane %3"], "t2": ["window logs"]]
        ))

        XCTAssertEqual(kept.turns.map(\.kind), [.user, .agent, .tool, .tool])
        XCTAssertEqual(
            kept.turns.map(\.text), ["deploy the api", "Running it in pane %3.", "run_command", "close_window"]
        )
        XCTAssertEqual(kept.turns[2].targets, ["pane %3"])
        XCTAssertEqual(kept.turns.map(\.outcome), [nil, nil, "done", "denied"])
        let ended = time.addingTimeInterval(60)
        XCTAssertEqual(kept.turns.map(\.time), [time, time.addingTimeInterval(5), ended, ended])
        XCTAssertEqual(kept.turns[0].id, "\(id.uuidString):u1")
        XCTAssertFalse(kept.turns.contains { $0.text.contains("make deploy") }, "a call's arguments are never kept")
    }

    func testSecretsAreScrubbedBeforeTheyAreKept() throws {
        let items: [AgentTranscriptItem] = [
            .user(id: "u1", text: "use GITHUB_TOKEN=ghp_abcdefghijklmnopqrstuvwxyz0123456789"),
            .agent(id: "a1", text: "Set AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", isFinal: true)
        ]
        let kept = try XCTUnwrap(AgentHistoryConversation(
            transcript: items, startedAt: clock, endedAt: clock, server: nil, session: nil, times: [:], targets: [:]
        ))
        XCTAssertFalse(kept.turns[0].text.contains("ghp_"), kept.turns[0].text)
        XCTAssertFalse(kept.turns[1].text.contains("wJalr"), kept.turns[1].text)
        XCTAssertTrue(kept.turns[0].text.contains(AgentSecretRedactor.replacement), kept.turns[0].text)
    }

    func testATranscriptWithNothingToKeepIsNoConversation() {
        let items: [AgentTranscriptItem] = [.agent(id: "a0", text: "Hel", isFinal: false), .user(id: "u1", text: "  ")]
        XCTAssertNil(AgentHistoryConversation(
            transcript: items, startedAt: clock, endedAt: clock, server: nil, session: nil, times: [:], targets: [:]
        ))
    }

    func testTargetsAreOnlyThePaneWindowSessionAndServer() {
        let arguments = Data(#"{"pane":"%3","text":"secret words","window":2,"session":"main","submit":true}"#.utf8)
        let targets = AgentHistoryConversation.targets(ofArguments: arguments)
        XCTAssertEqual(targets, ["session main", "window 2", "pane %3"])
        XCTAssertEqual(AgentHistoryConversation.targets(ofArguments: Data("not json".utf8)), [])
    }

    // MARK: The file

    func testAppendedConversationsRoundTripInOrder() {
        let first = conversation([turn("a:1", "first", time: clock)])
        let second = conversation([turn("b:1", "second", time: clock.addingTimeInterval(10))])
        store().append(first)
        store().append(second)
        XCTAssertEqual(store().load().conversations, [first, second])
    }

    func testTheFileIsExcludedFromBackup() throws {
        store().append(conversation([turn("a:1", "first", time: clock)]))
        let values = try directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }

    func testClearDeletesTurnsAndSummary() {
        var history = AgentHistory(conversations: [conversation([turn("a:1", "first", time: clock)])])
        history.compaction = AgentHistoryCompaction(
            summary: "## Goal", firstKeptTurnID: nil, updatedAt: clock, newestCoveredAt: clock, coveredTurnCount: 1
        )
        store().save(history)
        store().clear()
        XCTAssertEqual(store().load(), AgentHistory())
        store().clear() // nothing left to delete
    }

    func testAnUnreadableFileIsAnEmptyHistory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: store().fileURL)
        XCTAssertEqual(store().load(), AgentHistory())
    }

    // MARK: Retention

    func testTurnsOlderThanSevenDaysArePrunedOnLoadAndFromTheFile() {
        let old = turn("a:1", "old", time: clock.addingTimeInterval(-8 * day))
        let recent = turn("a:2", "recent", time: clock.addingTimeInterval(-6 * day))
        let gone = conversation([turn("b:1", "gone", time: clock.addingTimeInterval(-9 * day))])
        store().save(AgentHistory(conversations: [gone, conversation([old, recent])]))

        let loaded = store().load()
        XCTAssertEqual(loaded.turns.map(\.text), ["recent"])
        XCTAssertEqual(loaded.conversations.count, 1)
        let data = (try? Data(contentsOf: store().fileURL)) ?? Data()
        XCTAssertFalse(String(bytes: data, encoding: .utf8)?.contains("old") ?? true, "pruned turns stay in the file")
    }

    /// The summary outlives the turns it covers, until the newest of them is past the retention too.
    func testTheSummaryIsKeptUntilTheNewestTurnItCoversIsSevenDaysOld() {
        var history = AgentHistory()
        history.compaction = AgentHistoryCompaction(
            summary: "## Goal", firstKeptTurnID: nil, updatedAt: clock.addingTimeInterval(-6 * day),
            newestCoveredAt: clock.addingTimeInterval(-6 * day), coveredTurnCount: 4
        )
        store().save(history)
        XCTAssertNotNil(store().load().compaction)

        clock = clock.addingTimeInterval(2 * day)
        XCTAssertNil(store().load().compaction)
        XCTAssertTrue(store().load().isEmpty)
    }

    /// A compaction checks the count before it saves, so a clear made while it summarized wins.
    func testEachClearIsCounted() {
        let history = store()
        XCTAssertEqual(history.clearCount, 0)
        history.clear()
        history.clear()
        XCTAssertEqual(history.clearCount, 2)
    }
}
