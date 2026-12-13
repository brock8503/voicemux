import XCTest
@testable import VoiceMux

/// The user's chat history on the phone: the index and each conversation's file, the first line a row shows, Keep's
/// trimming, Clear History, and that none of it reaches the log.
@MainActor final class AgentChatLogStoreTests: XCTestCase {
    private var directory: URL!
    private final class Settings: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var retention = AgentChatLogRetention.days90
    }
    private let settings = Settings()
    private let day: TimeInterval = 24 * 60 * 60

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        VoiceMuxLogger.shared.store.clear()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func store() -> AgentChatLogStore {
        AgentChatLogStore(
            directory: directory, now: { [settings] in settings.now }, retention: { [settings] in settings.retention }
        )
    }

    private func conversation(
        _ turns: [(AgentHistoryTurn.Kind, String)] = [(.user, "deploy the api"), (.agent, "Done.")],
        endedDaysAgo: Double = 0,
        session: String? = "main",
        window: String? = "editor"
    ) -> AgentChatLogConversation {
        let ended = settings.now.addingTimeInterval(-endedDaysAgo * day)
        let id = UUID()
        let kept = turns.enumerated().map { index, turn in
            AgentHistoryTurn(id: "\(id):\(index)", kind: turn.0, text: turn.1, time: ended)
        }
        return AgentChatLogConversation(
            AgentHistoryConversation(
                id: id, startedAt: ended.addingTimeInterval(-60), server: "mac-mini", session: session, turns: kept
            ),
            window: window,
            endedAt: ended
        )
    }

    // MARK: Saving and reading

    func testASavedConversationIsListedAndReadsBackWhole() throws {
        let store = store()
        let saved = conversation()
        store.append(saved)

        let entry = try XCTUnwrap(store.entries().first)
        XCTAssertEqual(store.entries().count, 1)
        XCTAssertEqual(entry.id, saved.id)
        XCTAssertEqual(entry.session, "main")
        XCTAssertEqual(entry.window, "editor")
        XCTAssertEqual(entry.server, "mac-mini")
        XCTAssertEqual(entry.firstLine, "deploy the api")
        XCTAssertEqual(entry.turnCount, 2)
        XCTAssertEqual(store.conversation(saved.id), saved)
    }

    func testAReopenedStoreListsWhatWasSavedOldestFirst() {
        let older = conversation(endedDaysAgo: 2)
        let newer = conversation(endedDaysAgo: 1)
        store().append(older)
        store().append(newer)

        XCTAssertEqual(store().entries().map(\.id), [older.id, newer.id])
    }

    func testAnEmptyWindowIsKeptAsNone() {
        XCTAssertNil(conversation(window: "").window)
    }

    // MARK: First line

    func testTheFirstLineIsTheUsersFirstTurnElseTheAgents() {
        let userFirst = AgentChatLogEntry(conversation([(.agent, "Hi"), (.user, "list panes"), (.user, "thanks")]))
        XCTAssertEqual(userFirst.firstLine, "list panes")
        let agentOnly = AgentChatLogEntry(conversation([(.tool, "read_pane"), (.agent, "Nothing changed.")]))
        XCTAssertEqual(agentOnly.firstLine, "Nothing changed.")
    }

    func testTheFirstLineStopsAtANewlineAndAtItsLimit() {
        let multiline = AgentChatLogEntry(conversation([(.user, "  first line  \nsecond line")]))
        XCTAssertEqual(multiline.firstLine, "first line")

        let long = String(repeating: "a", count: 200)
        let cut = AgentChatLogEntry(conversation([(.user, long)]))
        XCTAssertEqual(cut.firstLine.count, AgentChatLogEntry.firstLineLimit)
        XCTAssertTrue(cut.firstLine.hasSuffix("…"))
    }

    // MARK: Keep

    func testEachKeepTrimsAtItsCutoff() {
        for (retention, keptDays, goneDays) in [
            (AgentChatLogRetention.week, 6.9, 7.1), (.days30, 29.9, 30.1), (.days90, 89.9, 90.1)
        ] {
            try? FileManager.default.removeItem(at: directory)
            settings.retention = retention
            let kept = conversation(endedDaysAgo: keptDays)
            let gone = conversation(endedDaysAgo: goneDays)
            store().append(gone)
            store().append(kept)

            XCTAssertEqual(store().entries().map(\.id), [kept.id], "\(retention)")
            XCTAssertNil(store().conversation(gone.id), "\(retention) left the file")
        }
    }

    func testForeverKeepsAConversationYearsOld() {
        settings.retention = .forever
        let old = conversation(endedDaysAgo: 730)
        store().append(old)

        XCTAssertEqual(store().entries().map(\.id), [old.id])
    }

    func testAShorterKeepTrimsAtOnce() {
        let recent = conversation(endedDaysAgo: 1)
        let month = conversation(endedDaysAgo: 20)
        let store = store()
        store.append(month)
        store.append(recent)

        settings.retention = .week
        store.trim()

        XCTAssertEqual(store.entries().map(\.id), [recent.id])
        let files = try? FileManager.default.contentsOfDirectory(
            at: store.conversationsURL, includingPropertiesForKeys: nil
        )
        XCTAssertEqual(files?.count, 1)
    }

    func testAConversationFileWithoutAnIndexEntryIsRemovedOnTrim() throws {
        let store = store()
        let kept = conversation()
        store.append(kept)
        let orphan = conversation()
        let data = try JSONEncoder().encode(orphan)
        try data.write(to: store.conversationURL(orphan.id))

        store.trim()

        XCTAssertFalse(FileManager.default.fileExists(atPath: store.conversationURL(orphan.id).path))
        XCTAssertNotNil(store.conversation(kept.id))
    }

    func testAnUnreadableIndexIsRebuiltFromTheConversations() throws {
        let store = store()
        let saved = conversation()
        store.append(saved)
        try Data("not json".utf8).write(to: store.indexURL)

        XCTAssertEqual(store.entries().map(\.id), [saved.id])
    }

    // MARK: Clear History

    func testClearDeletesEverySavedConversation() {
        let store = store()
        store.append(conversation())
        store.append(conversation())

        store.clear()

        XCTAssertEqual(store.entries(), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.directory.path))
    }

    func testClearingTheChatHistoryLeavesTheAgentsMemory() {
        let memoryDirectory = directory.appendingPathComponent("memory")
        let memory = AgentHistoryStore(directory: memoryDirectory, now: { [settings] in settings.now })
        let saved = conversation()
        memory.append(saved.turns)
        let log = AgentChatLogStore(
            directory: directory.appendingPathComponent("log"), now: { [settings] in settings.now },
            retention: { .days90 }
        )
        log.append(saved)

        log.clear()

        XCTAssertEqual(memory.load().conversations, [saved.turns])
    }

    // MARK: Privacy

    func testTheLogHasCountsButNoWordsOrNames() {
        let secretWords = "do not log this text"
        let store = store()
        store.append(
            conversation([(.user, secretWords)], session: "never-logged-session", window: "never-logged-window")
        )
        _ = store.entries()
        store.clear()

        let logStore = VoiceMuxLogger.shared.store
        logStore.flush()
        let log = logStore.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
        XCTAssertTrue(log.contains("chatLog.saved"))
        XCTAssertFalse(log.contains(secretWords))
        XCTAssertFalse(log.contains("never-logged-session"))
        XCTAssertFalse(log.contains("never-logged-window"))
        XCTAssertFalse(log.contains(directory.lastPathComponent))
    }
}
