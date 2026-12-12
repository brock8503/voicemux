import XCTest
@testable import VoiceMux

/// The session keeps each conversation that ends and tells a new one what it remembers, after the style.
@MainActor final class AgentHistorySessionTests: XCTestCase {
    private var directory: URL!
    private var defaults: UserDefaults!
    private var suite: String!
    private var store: AgentHistoryStore!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        suite = "AgentHistorySessionTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        store = AgentHistoryStore(directory: directory)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: suite)
    }

    private struct FixedSummarizer: AgentHistorySummarizing {
        func summarize(previousSummary: String?, conversation: String) async throws -> String { "## Goal\nShip it" }
    }

    private struct Setup {
        let session: AgentSession
        let transports: [ScriptedAgentTransport]
        let keeper: AgentHistoryKeeper
    }

    private func makeSession(
        _ scripts: [AgentScript] = [.echo], summarizer: (any AgentHistorySummarizing)? = nil
    ) -> Setup {
        let transports = scripts.map { ScriptedAgentTransport(script: $0) }
        var next = 0
        let keeper = AgentHistoryKeeper(store: store, defaults: defaults, summarizer: { summarizer })
        let session = AgentSession(
            transportFactory: {
                defer { next += 1 }
                return transports[next]
            },
            contextProvider: { ["remux_server": "mac-mini", "remux_session": "main"] },
            history: keeper
        )
        return Setup(session: session, transports: transports, keeper: keeper)
    }

    private func seed(_ text: String = "deploy the api", at time: Date = Date().addingTimeInterval(-3600)) {
        store.append(AgentHistoryConversation(
            id: UUID(), startedAt: time, server: "mac-mini", session: "main",
            turns: [AgentHistoryTurn(id: "seed:1", kind: .user, text: text, time: time)]
        ))
    }

    private func converse(_ session: AgentSession, _ text: String) async {
        await session.send(text)
        _ = await agentWaitUntil { session.transcript.last?.plainText == "echo: \(text)" }
    }

    func testANewConversationIsToldWhatItRemembersAfterTheStyle() async {
        seed()
        let setup = makeSession()
        let (session, transports) = (setup.session, setup.transports)
        await launchLive(session)
        await session.pushContext("User switched to session base.")
        let updates = transports[0].contextUpdates
        XCTAssertEqual(updates.count, 3, "\(updates)")
        XCTAssertEqual(updates.first, agentStyle)
        XCTAssertTrue(updates.dropFirst().first?.hasPrefix(AgentHistoryMemory.heading) == true, "\(updates)")
        XCTAssertTrue(updates.dropFirst().first?.contains("[User]: deploy the api") == true, "\(updates)")
        XCTAssertEqual(updates.last, "User switched to session base.")
    }

    func testNothingIsToldWithoutHistory() async {
        let setup = makeSession()
        let (session, transports) = (setup.session, setup.transports)
        await launchLive(session)
        await session.pushContext("probe")
        XCTAssertEqual(transports[0].contextUpdates, [agentStyle, "probe"])
    }

    func testAnEndedConversationIsKeptWithWhereItWas() async {
        let session = makeSession().session
        await launchLive(session)
        await converse(session, "hello")
        await session.end()

        let history = store.load()
        XCTAssertEqual(history.turns.map(\.text), ["hello", "echo: hello"])
        XCTAssertEqual(history.conversations.first?.server, "mac-mini")
        XCTAssertEqual(history.conversations.first?.session, "main")
    }

    func testAToolCallIsKeptWithItsTargetsAndOutcome() async {
        let script = AgentScript(steps: [
            .init(on: .start, emit: [.phase(.live)]),
            .init(on: .text, emit: [
                .toolCall(id: "call-1", name: "run_command", arguments: .object(["pane": .string("%3")])),
                .agent(text: "Ran it.", final: true)
            ])
        ])
        let session = makeSession([script]).session
        session.toolHandler = { _ in .result("ok") }
        await launchLive(session)
        await session.send("run the tests")
        _ = await agentWaitUntil { session.transcript.last?.plainText == "Ran it." }
        await session.end()

        let tool = store.load().turns.first { $0.kind == .tool }
        XCTAssertEqual(tool?.text, "run_command")
        XCTAssertEqual(tool?.targets, ["pane %3"])
        XCTAssertEqual(tool?.outcome, "done")
    }

    /// A voice conversation that carries a text one on keeps each turn once, under one conversation.
    func testVoiceCarryingOnTextKeepsEachTurnOnce() async {
        let setup = makeSession([.echo, .echo])
        let (session, transports) = (setup.session, setup.transports)
        await launchLive(session)
        await converse(session, "hello")
        await session.launch(mode: .voice, presentation: .voice)
        _ = await agentWaitUntil { session.phase == .live && transports[1].contextUpdates.count == 2 }
        await session.end()
        await session.end()

        let history = store.load()
        XCTAssertEqual(history.conversations.count, 1)
        XCTAssertEqual(history.turns.map(\.text), ["hello", "echo: hello"])
    }

    func testOffNeitherKeepsNorTellsAndDeletesNothing() async {
        seed()
        defaults.set(false, forKey: AgentHistoryKeeper.isEnabledKey)
        let setup = makeSession()
        let (session, transports) = (setup.session, setup.transports)
        await launchLive(session)
        await converse(session, "hello")
        await session.pushContext("probe")
        await session.end()

        XCTAssertEqual(transports[0].contextUpdates, [agentStyle, "probe"])
        XCTAssertEqual(store.load().turns.map(\.text), ["deploy the api"])
    }

    func testAnEndedConversationIsCompactedInTheBackground() async {
        let padding = String(repeating: "x", count: 4000)
        for index in 0..<6 {
            seed("request \(index) \(padding)", at: Date().addingTimeInterval(Double(index - 10) * 60))
        }
        let setup = makeSession(summarizer: FixedSummarizer())
        let (session, keeper) = (setup.session, setup.keeper)
        await launchLive(session)
        await converse(session, "hello")
        await session.end()
        await keeper.compaction?.value

        let compaction = store.load().compaction
        XCTAssertEqual(compaction?.summary.hasPrefix("## Goal\nShip it"), true, "\(String(describing: compaction))")
        XCTAssertEqual(store.load().turns.count, 8, "summarized turns stay for recall")
    }

    func testClearingDeletesTheTurnsAndTheSummary() {
        seed()
        let keeper = makeSession().keeper
        keeper.clear()
        XCTAssertTrue(store.load().isEmpty)
    }

    private final class GatedSummarizer: AgentHistorySummarizing, @unchecked Sendable {
        let gate: AgentTestGate
        init(gate: AgentTestGate) { self.gate = gate }
        func summarize(previousSummary: String?, conversation: String) async throws -> String {
            await gate.wait()
            return "## Goal\nShip it"
        }
    }

    /// Settings clears the store itself; a compaction summarizing then doesn't put the history back.
    func testAClearWhileCompactingWins() async {
        let padding = String(repeating: "x", count: 4000)
        for index in 0..<6 {
            seed("request \(index) \(padding)", at: Date().addingTimeInterval(Double(index - 10) * 60))
        }
        let gate = AgentTestGate()
        let keeper = AgentHistoryKeeper(store: store, defaults: defaults, summarizer: { GatedSummarizer(gate: gate) })
        keeper.record(AgentHistoryConversation(
            id: UUID(), startedAt: Date(), server: nil, session: nil,
            turns: [AgentHistoryTurn(id: "new:1", kind: .user, text: "hello", time: Date())]
        ))
        let summarizing = await agentWaitUntil { gate.arrivals == 1 }
        XCTAssertTrue(summarizing)
        store.clear()
        gate.open()
        await keeper.compaction?.value
        XCTAssertTrue(store.load().isEmpty, "\(store.load().turns.count) turns came back")
    }
}
