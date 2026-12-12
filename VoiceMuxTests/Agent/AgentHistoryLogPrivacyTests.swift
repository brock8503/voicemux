import XCTest
@testable import VoiceMux

/// The agent's history never reaches the log or its export: not the turns, the sessions, the memory, a search or
/// a summary, even when saving fails. The log has events and counts only.
@MainActor final class AgentHistoryLogPrivacyTests: XCTestCase {
    private let secretWords = "do not log this text"
    private let secretSession = "never-logged-session"
    private var directory: URL!
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        suite = "AgentHistoryLogPrivacyTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        VoiceMuxLogger.shared.store.clear()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: suite)
    }

    private struct EchoingSummarizer: AgentHistorySummarizing {
        func summarize(previousSummary: String?, conversation: String) async throws -> String { conversation }
    }

    private func log() -> String {
        let store = VoiceMuxLogger.shared.store
        store.flush()
        return store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
    }

    private func converse(store: AgentHistoryStore) async -> AgentHistoryKeeper {
        let script = AgentScript(steps: [
            .init(on: .start, emit: [.phase(.live)]),
            .init(on: .text, emit: [
                .toolCall(id: "recall-1", name: "recall_history", arguments: .object(["query": .string("log")])),
                .agent(text: "echo: {text}", final: true)
            ])
        ])
        let keeper = AgentHistoryKeeper(store: store, defaults: defaults, summarizer: { EchoingSummarizer() })
        let transports = (0..<3).map { _ in ScriptedAgentTransport(script: script) }
        var next = 0
        let session = AgentSession(
            transportFactory: {
                defer { next += 1 }
                return transports[next]
            },
            contextProvider: { ["remux_server": "mac-mini", "remux_session": self.secretSession] },
            history: keeper
        )
        // Three long conversations pass the compaction threshold.
        for _ in transports {
            await launchLive(session)
            await session.send(secretWords + " " + String(repeating: "padding ", count: 1500))
            _ = await agentWaitUntil { session.transcript.last?.plainText.hasPrefix("echo:") == true }
            await session.end()
            await keeper.compaction?.value
        }
        return keeper
    }

    func testAConversationsWordsNeverReachTheLog() async {
        let store = AgentHistoryStore(directory: directory)
        let keeper = await converse(store: store)
        keeper.clear()

        let text = log()
        XCTAssertTrue(text.contains("context.memorySent"), text)
        XCTAssertTrue(text.contains("history.recalled"), text)
        XCTAssertTrue(text.contains("history.compacted"), text)
        XCTAssertFalse(text.contains(secretWords), text)
        XCTAssertFalse(text.contains(secretSession), text)
        XCTAssertFalse(text.contains("padding"), text)
    }

    func testAFailedSaveLogsNoWords() async throws {
        // A file where the directory should be makes every save fail.
        try Data().write(to: directory)
        _ = await converse(store: AgentHistoryStore(directory: directory))

        let text = log()
        XCTAssertTrue(text.contains("history.saveFailed"), text)
        XCTAssertFalse(text.contains(secretWords), text)
        XCTAssertFalse(text.contains(secretSession), text)
    }

    func testTheHistoryIsKeptApartFromTheLogs() {
        XCTAssertFalse(AgentHistoryStore.defaultDirectory.path.hasPrefix(VoiceMuxLogStore.defaultDirectory.path))
    }
}
