import XCTest
@testable import VoiceMux

/// A conversation that ends goes to the agent's memory while "Remember conversations" is on and to the user's chat
/// history while "Save chat history" is on, each apart from the other, built and scrubbed once for both.
@MainActor final class AgentHistoryKeeperChatLogTests: XCTestCase {
    private var directory: URL!
    private var suite: String!
    private var defaults: UserDefaults!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        suite = "AgentHistoryKeeperChatLogTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: suite)
    }

    private struct NoSummarizer: AgentHistorySummarizing {
        func summarize(previousSummary: String?, conversation: String) async throws -> String { "" }
    }

    private lazy var memory = AgentHistoryStore(directory: directory.appendingPathComponent("memory"))
    private lazy var log = AgentChatLogStore(
        directory: directory.appendingPathComponent("log"), now: { [now] in now }, retention: { .days90 }
    )

    private func keeper(remembers: Bool, saves: Bool) -> AgentHistoryKeeper {
        defaults.set(remembers, forKey: AgentHistoryKeeper.isEnabledKey)
        defaults.set(saves, forKey: AgentChatLogSettings.isOnKey)
        return AgentHistoryKeeper(
            store: memory, chatLog: log, defaults: defaults, summarizer: { NoSummarizer() }, now: { [now] in now }
        )
    }

    private let transcript: [AgentTranscriptItem] = [
        .user(id: "u1", text: "deploy the api"),
        .agent(id: "a1", text: "Deploying.", isFinal: true)
    ]

    private func recording(window: String? = "editor") -> AgentHistoryRecording {
        var recording = AgentHistoryRecording()
        var context = ["remux_server": "mac-mini", "remux_session": "main"]
        context["remux_window"] = window
        recording.begin(context: context, at: now)
        return recording
    }

    func testWithOnlyTheChatHistoryOnTheConversationGoesThereAndNotToMemory() throws {
        let keeper = keeper(remembers: false, saves: true)
        var recording = recording()

        keeper.record(transcript, noted: &recording)

        XCTAssertTrue(memory.load().isEmpty)
        XCTAssertNil(keeper.compaction, "only memory compacts")
        let entry = try XCTUnwrap(log.entries().first)
        XCTAssertEqual(entry.firstLine, "deploy the api")
        XCTAssertEqual(entry.session, "main")
        XCTAssertEqual(entry.window, "editor")
        XCTAssertEqual(entry.endedAt, now)
    }

    func testWithOnlyMemoryOnTheChatHistoryKeepsNothing() {
        let keeper = keeper(remembers: true, saves: false)
        var recording = recording()

        keeper.record(transcript, noted: &recording)

        XCTAssertEqual(memory.load().conversations.count, 1)
        XCTAssertEqual(log.entries(), [])
    }

    func testWithBothOffNothingIsBuiltOrMarkedKept() {
        var recording = recording()
        keeper(remembers: false, saves: false).record(transcript, noted: &recording)

        XCTAssertTrue(memory.load().isEmpty)
        XCTAssertEqual(log.entries(), [])
        XCTAssertNotNil(recording.conversation(from: transcript), "the turns weren't marked kept")
    }

    func testWithBothOnOneBuildGoesToBoth() throws {
        let keeper = keeper(remembers: true, saves: true)
        var recording = recording()

        keeper.record(transcript, noted: &recording)

        let remembered = try XCTUnwrap(memory.load().conversations.first)
        let saved = try XCTUnwrap(log.conversation(remembered.id))
        XCTAssertEqual(saved.turns, remembered)
        XCTAssertNil(recording.conversation(from: transcript), "the turns count as kept")
    }

    func testAnEmptyWindowIsNoneAndAWindowNameIsScrubbed() throws {
        XCTAssertNil(recording(window: "").window)

        let secret = "ghp_" + String(repeating: "a", count: 36)
        let scrubbed = AgentSecretRedactor().scrub(secret)
        XCTAssertNotEqual(scrubbed, secret, "the redactor should scrub a GitHub token")
        XCTAssertEqual(recording(window: secret).window, scrubbed)
    }

    func testTheChatHistoryKeepsSecretsScrubbedAsMemoryDoes() throws {
        let secret = "ghp_" + String(repeating: "b", count: 36)
        let keeper = keeper(remembers: true, saves: true)
        var recording = recording()

        keeper.record([.user(id: "u1", text: "use token \(secret) please")], noted: &recording)

        let remembered = try XCTUnwrap(memory.load().conversations.first?.turns.first?.text)
        let saved = try XCTUnwrap(log.conversation(XCTUnwrap(log.entries().first).id)?.turns.turns.first?.text)
        XCTAssertFalse(saved.contains(secret))
        XCTAssertEqual(saved, remembered)
    }
}
