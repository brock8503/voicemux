import XCTest
@testable import VoiceMux

/// recall_history: a keyword search of the kept turns, answered by the session from its history.
@MainActor final class AgentHistoryRecallTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_768_492_800)
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func turn(
        _ id: String, _ kind: AgentHistoryTurn.Kind, _ text: String, hoursAgo: Double, targets: [String] = []
    ) -> AgentHistoryTurn {
        AgentHistoryTurn(
            id: id, kind: kind, text: text, targets: targets, outcome: kind == .tool ? "done" : nil,
            time: now.addingTimeInterval(-hoursAgo * 3600)
        )
    }

    private var history: AgentHistory {
        AgentHistory(conversations: [
            AgentHistoryConversation(
                id: UUID(), startedAt: now.addingTimeInterval(-20 * 3600), server: "mac-mini", session: "api",
                turns: [
                    turn("1", .user, "Deploy the API to staging", hoursAgo: 20),
                    turn("2", .tool, "run_command", hoursAgo: 20, targets: ["pane %3"]),
                    turn("3", .agent, "Deployed the api; staging is green.", hoursAgo: 20)
                ]
            ),
            AgentHistoryConversation(
                id: UUID(), startedAt: now.addingTimeInterval(-3600), server: "mac-mini", session: "logs",
                turns: [turn("4", .user, "tail the staging logs", hoursAgo: 1)]
            )
        ])
    }

    private func object(_ output: AgentToolOutput) throws -> [String: Any] {
        let data = Data(try output.jsonString().utf8)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testTheBestMatchesComeFirstThenTheNewest() {
        let found = AgentHistoryRecall.matches(in: history, query: "deploy staging", limit: 5)
        XCTAssertEqual(found.map(\.turn.id), ["1", "3", "4"])
    }

    func testCaseAccentsAndTargetsMatch() {
        XCTAssertEqual(AgentHistoryRecall.matches(in: history, query: "DÉPLOY", limit: 5).map(\.turn.id), ["1", "3"])
        XCTAssertEqual(AgentHistoryRecall.matches(in: history, query: "%3", limit: 5).map(\.turn.id), ["2"])
    }

    func testTheLimitHolds() {
        XCTAssertEqual(AgentHistoryRecall.matches(in: history, query: "staging", limit: 1).map(\.turn.id), ["4"])
    }

    func testTheOutputSaysWhenAndWhere() throws {
        let output = try AgentHistoryRecall.output(
            history, arguments: Data(#"{"query":"deploy","limit":1}"#.utf8), now: now, calendar: calendar
        )
        let matches = try XCTUnwrap(try object(output)["matches"] as? [[String: Any]])
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(matches[0]["when"] as? String, "Yesterday 20:00")
        XCTAssertEqual(matches[0]["session"] as? String, "api")
        XCTAssertEqual(matches[0]["server"] as? String, "mac-mini")
        XCTAssertEqual(matches[0]["speaker"] as? String, "user")
        XCTAssertEqual(matches[0]["text"] as? String, "Deploy the API to staging")
    }

    func testAToolMatchCarriesItsTargetsAndOutcome() throws {
        let output = try AgentHistoryRecall.output(
            history, arguments: Data(#"{"query":"run_command"}"#.utf8), now: now, calendar: calendar
        )
        let match = try XCTUnwrap((try object(output)["matches"] as? [[String: Any]])?.first)
        XCTAssertEqual(match["speaker"] as? String, "tool")
        XCTAssertEqual(match["targets"] as? [String], ["pane %3"])
        XCTAssertEqual(match["outcome"] as? String, "done")
    }

    func testNoMatchSaysSo() throws {
        let output = try AgentHistoryRecall.output(
            history, arguments: Data(#"{"query":"kubernetes"}"#.utf8), now: now, calendar: calendar
        )
        let result = try object(output)
        XCTAssertEqual((result["matches"] as? [Any])?.count, 0)
        XCTAssertNotNil(result["note"] as? String)
    }

    func testAQueryWithoutWordsIsRefused() {
        XCTAssertThrowsError(try AgentHistoryRecall.output(
            history, arguments: Data(#"{"query":"  ?! "}"#.utf8), now: now, calendar: calendar
        ))
        XCTAssertThrowsError(try AgentHistoryRecall.output(
            history, arguments: Data(#"{"query":"api","limit":50}"#.utf8), now: now, calendar: calendar
        ))
    }

    // MARK: The session answers it

    private func recallThroughSession(enabled: Bool) async throws -> AgentToolReply? {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "AgentHistoryRecallTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(enabled, forKey: AgentHistoryKeeper.isEnabledKey)
        let store = AgentHistoryStore(directory: directory)
        store.append(AgentHistoryConversation(
            id: UUID(), startedAt: Date(), server: nil, session: "api",
            turns: [AgentHistoryTurn(id: "1", kind: .user, text: "deploy the api", time: Date())]
        ))
        let script = AgentScript(steps: [
            .init(on: .start, emit: [.phase(.live)]),
            .init(on: .text, emit: [
                .toolCall(id: "recall-1", name: "recall_history", arguments: .object(["query": .string("deploy")]))
            ])
        ])
        let transport = ScriptedAgentTransport(script: script)
        let session = AgentSession(
            transportFactory: { transport }, contextProvider: { [:] },
            history: AgentHistoryKeeper(store: store, defaults: defaults, summarizer: { nil })
        )
        var routed = false
        session.toolHandler = { _ in
            routed = true
            return .result("{}")
        }
        await launchLive(session)
        await session.send("what did we deploy")
        _ = await agentWaitUntil { transport.toolReplies["recall-1"] != nil }
        XCTAssertFalse(routed, "the router was asked")
        return transport.toolReplies["recall-1"]
    }

    func testTheSessionAnswersFromItsHistory() async throws {
        let reply = try await recallThroughSession(enabled: true)
        guard case .result(let json)? = reply else { return XCTFail("\(String(describing: reply))") }
        XCTAssertTrue(json.contains("deploy the api"), json)
    }

    func testOffTheSessionRecallsNothing() async throws {
        let reply = try await recallThroughSession(enabled: false)
        guard case .result(let json)? = reply else { return XCTFail("\(String(describing: reply))") }
        XCTAssertFalse(json.contains("deploy the api"), json)
        XCTAssertTrue(json.contains("off in Settings"), json)
    }
}
