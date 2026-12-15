import XCTest
@testable import VoiceMux

/// The Conversations page's grouping by day and each row's place.
final class AgentChatLogViewTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func entry(hoursAgo: Double, session: String? = "main", window: String? = "editor") -> AgentChatLogEntry {
        let started = now.addingTimeInterval(-hoursAgo * 3600)
        let id = UUID()
        return AgentChatLogEntry(AgentChatLogConversation(
            AgentHistoryConversation(
                id: id, startedAt: started, server: "mac-mini", session: session,
                turns: [AgentHistoryTurn(id: "\(id):u", kind: .user, text: "hi", time: started)]
            ),
            window: window,
            endedAt: started.addingTimeInterval(60)
        ))
    }

    func testDaysAreNewestFirstWithTodayAndYesterday() {
        let today = entry(hoursAgo: 1)
        let yesterday = entry(hoursAgo: 25)
        let older = entry(hoursAgo: 24 * 5)
        let earlierToday = entry(hoursAgo: 2)

        let days = AgentChatLogView.days([older, yesterday, earlierToday, today], now: now, calendar: calendar)

        XCTAssertEqual(days.map(\.title).prefix(2), ["Today", "Yesterday"])
        XCTAssertEqual(days.count, 3)
        XCTAssertEqual(days[0].entries.map(\.id), [today.id, earlierToday.id])
        XCTAssertEqual(days[2].entries.map(\.id), [older.id])
    }

    func testTheSameDateInAnotherYearIsItsOwnDayAndShowsItsYear() {
        // Tue, Jan 12 in 2027 (three days before now) and in 2021, 2191 days earlier.
        let thisYear = entry(hoursAgo: 24 * 3)
        let sixYearsAgo = entry(hoursAgo: 24 * (3 + 2191))

        let days = AgentChatLogView.days([sixYearsAgo, thisYear], now: now, calendar: calendar)

        XCTAssertEqual(days.count, 2)
        XCTAssertNotEqual(days[0].start, days[1].start)
        XCTAssertFalse(days[0].title.contains("2027"))
        XCTAssertTrue(days[1].title.contains("2021"), days[1].title)
    }

    func testThePlaceIsSessionAndWindowTheSessionAloneOrHome() {
        XCTAssertEqual(entry(hoursAgo: 1).place, "main > editor")
        XCTAssertEqual(entry(hoursAgo: 1, window: nil).place, "main")
        XCTAssertEqual(entry(hoursAgo: 1, session: nil, window: nil).place, "Home")
    }

    /// The clear button is named for the page, Conversations, and its dialog confirms with Clear All, as Composer
    /// History's does.
    func testTheClearButtonNamesTheConversationsAndItsDialogSaysClearAll() {
        XCTAssertEqual(AgentChatLogView.clearTitle, "Clear Conversations")
        XCTAssertEqual(AgentChatLogView.clearConfirm, "Clear All")
    }
}
