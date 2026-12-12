import XCTest
@testable import VoiceMux

/// What a new conversation is told of earlier ones.
final class AgentHistoryMemoryTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }()
    /// Thursday 15 January 2026, 16:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_768_492_800)

    private func turn(
        _ id: String, _ kind: AgentHistoryTurn.Kind, _ text: String, hoursAgo: Double
    ) -> AgentHistoryTurn {
        AgentHistoryTurn(id: id, kind: kind, text: text, time: now.addingTimeInterval(-hoursAgo * 3600))
    }

    private func conversation(_ session: String?, _ turns: [AgentHistoryTurn]) -> AgentHistoryConversation {
        AgentHistoryConversation(
            id: UUID(), startedAt: turns[0].time, server: "mac-mini", session: session, turns: turns
        )
    }

    func testNoHistoryTellsNothing() {
        XCTAssertNil(AgentHistoryMemory.text(AgentHistory(), now: now, calendar: calendar))
    }

    func testRecentTurnsAreToldByConversationNewestLast() {
        let history = AgentHistory(conversations: [
            conversation("logs", [turn("a:1", .user, "tail the logs", hoursAgo: 30)]),
            conversation("main", [
                turn("b:1", .user, "deploy the api", hoursAgo: 2),
                AgentHistoryTurn(id: "b:2", kind: .tool, text: "run_command", targets: ["pane %3"], outcome: "done",
                                 time: now.addingTimeInterval(-7100)),
                turn("b:3", .agent, "Deployed.", hoursAgo: 1.9)
            ]),
            conversation(nil, [turn("c:1", .user, "list servers", hoursAgo: 0.5)])
        ])
        XCTAssertEqual(AgentHistoryMemory.text(history, now: now, calendar: calendar), """
            Memory from earlier conversations:

            Recent turns, newest last:
            Yesterday 10:00, session logs:
            [User]: tail the logs

            Earlier today 14:00, session main:
            [User]: deploy the api
            [Agent tool calls]: run_command(pane %3) → done
            [Agent]: Deployed.

            Earlier today 15:30, Home:
            [User]: list servers
            """)
    }

    func testTheSummaryComesFirstAndCoveredTurnsAreLeftOut() throws {
        var history = AgentHistory(conversations: [
            conversation("main", [
                turn("a:1", .user, "old request", hoursAgo: 50), turn("a:2", .user, "kept", hoursAgo: 3)
            ])
        ])
        history.compaction = AgentHistoryCompaction(
            summary: "## Goal\nShip the api", firstKeptTurnID: "a:2", updatedAt: now,
            newestCoveredAt: now.addingTimeInterval(-50 * 3600), coveredTurnCount: 1
        )
        let text = try XCTUnwrap(AgentHistoryMemory.text(history, now: now, calendar: calendar))
        let opening = "Memory from earlier conversations:\n\nSummary of older conversations:\n## Goal\nShip the api"
        XCTAssertTrue(text.hasPrefix(opening), text)
        XCTAssertTrue(text.hasSuffix("[User]: kept"), text)
        XCTAssertFalse(text.contains("old request"), text)
    }

    func testOverTheBudgetTheOldestTurnsGoFirst() throws {
        let padding = String(repeating: "x", count: 200)
        let turns = (0..<30).map { turn("a:\($0)", .user, "request \($0) " + padding, hoursAgo: Double(30 - $0)) }
        let history = AgentHistory(conversations: [conversation("main", turns)])
        let text = try XCTUnwrap(AgentHistoryMemory.text(history, now: now, calendar: calendar, budget: 500))
        XCTAssertLessThanOrEqual(AgentHistoryText.tokens(text), 500)
        XCTAssertTrue(text.contains("request 29 "), "the newest turn was dropped")
        XCTAssertFalse(text.contains("request 0 "), "the oldest turn was kept")
    }

    func testAtMostTwentyTurnsAreTold() throws {
        let turns = (0..<25).map { turn("a:\($0)", .user, "request \($0)", hoursAgo: Double(25 - $0)) }
        let text = try XCTUnwrap(AgentHistoryMemory.text(AgentHistory(conversations: [conversation("main", turns)]),
                                                         now: now, calendar: calendar))
        XCTAssertEqual(text.components(separatedBy: "[User]: ").count - 1, 20)
        XCTAssertTrue(text.contains("request 5\n"), text)
        XCTAssertFalse(text.contains("request 4\n"), text)
    }

    func testWhenATurnWas() {
        let time = { (hours: Double) in self.now.addingTimeInterval(-hours * 3600) }
        XCTAssertEqual(AgentHistoryMemory.when(time(1), now: now, calendar: calendar), "Earlier today 15:00")
        XCTAssertEqual(AgentHistoryMemory.when(time(20), now: now, calendar: calendar), "Yesterday 20:00")
        XCTAssertEqual(AgentHistoryMemory.when(time(72), now: now, calendar: calendar), "Monday 16:00")
        XCTAssertEqual(AgentHistoryMemory.when(time(24 * 9), now: now, calendar: calendar), "6 Jan 16:00")
    }
}
