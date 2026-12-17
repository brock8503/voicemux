import XCTest
@testable import VoiceMux

/// The History menu's rows: the places the user has been, newest first, at most five, without the window on screen.
/// A place in the session on screen is drawn from its live window, which Edit opens the actions of in place.
final class TerminalNavigationHistoryTests: XCTestCase {
    private let here = UUID()
    private let elsewhere = UUID()
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func entry(
        _ name: String,
        index: Int,
        session: String = "main",
        server: SavedServer.ID? = nil,
        minutesAgo: Double
    ) -> TerminalNavigationHistoryEntry {
        TerminalNavigationHistoryEntry(
            id: "\(session):\(index)",
            serverID: server ?? here,
            route: .recent(UUID()),
            sessionName: session,
            tmuxWindowID: "@\(index)",
            index: index,
            windowName: name,
            lastSeen: start.addingTimeInterval(-minutesAgo * 60)
        )
    }

    private func window(_ name: String, index: Int, isCurrent: Bool = false) -> TerminalNavigationWindow {
        TerminalNavigationWindow(id: UUID(), name: name, paneCount: 1, isCurrent: isCurrent, index: index)
    }

    private func rows(
        _ entries: [TerminalNavigationHistoryEntry],
        windows: [TerminalNavigationWindow] = []
    ) -> [TerminalNavigationHistory.Row] {
        TerminalNavigationHistory.rows(entries, serverID: here, sessionName: "main", windows: windows)
    }

    func testRowsAreNewestFirstAndAtMostFive() {
        let entries = (1...7).map { entry("w\($0)", index: $0, session: "api", minutesAgo: Double(8 - $0)) }
        XCTAssertEqual(rows(entries).map(\.title), ["w7", "w6", "w5", "w4", "w3"])
    }

    func testTheWindowOnScreenIsLeftOut() {
        let windows = [window("editor", index: 0, isCurrent: true), window("logs", index: 1)]
        let entries = [entry("editor", index: 0, minutesAgo: 0), entry("logs", index: 1, minutesAgo: 1)]
        XCTAssertEqual(rows(entries, windows: windows).map(\.title), ["logs"])
    }

    func testAPlaceInTheSessionOnScreenTakesItsLiveWindow() {
        let logs = window("tail", index: 1)
        let windows = [window("editor", index: 0), logs]
        let row = rows([entry("logs", index: 1, minutesAgo: 1)], windows: windows).first
        XCTAssertEqual(row?.window?.id, logs.id)
        XCTAssertEqual(row?.title, "tail")
        XCTAssertEqual(row?.index, 1)
    }

    func testAPlaceWhoseWindowIsGoneFromTheSessionOnScreenIsLeftOut() {
        let entries = [
            entry("closed", index: 3, minutesAgo: 1), entry("server", index: 2, session: "api", minutesAgo: 2)
        ]
        XCTAssertEqual(rows(entries, windows: [window("editor", index: 0)]).map(\.title), ["server"])
    }

    func testAPlaceInAnotherSessionKeepsItsOwnNameAndHasNoLiveWindow() {
        let same = entry("server", index: 1, session: "main", server: elsewhere, minutesAgo: 1)
        let row = rows([same], windows: [window("editor", index: 1)]).first
        XCTAssertNil(row?.window)
        XCTAssertEqual(row?.title, "server")
        XCTAssertEqual(row?.sessionName, "main")
    }

    func testAPlaceListedTwiceShowsOnce() {
        let entries = [1.0, 2.0].map { entry("a", index: 1, session: "api", minutesAgo: $0) }
        XCTAssertEqual(rows(entries).count, 1)
    }

    /// Until a place is recorded, as in every build before tmux keeps history, the button opens the windows.
    func testTheButtonOpensTheWindowsUntilThereIsAPlace() {
        var history = TerminalNavigationHistory()
        XCTAssertEqual(history.buttonLevel, .windows)
        history.entries = [entry("logs", index: 1, minutesAgo: 1)]
        XCTAssertEqual(history.buttonLevel, .history)
    }

    /// Edit on a place opens its window's actions; Back from them returns to History, not to the windows.
    func testBackFromAPlacesActionsReturnsToHistory() {
        let windowID = UUID()
        XCTAssertEqual(TerminalNavigationMenuLevel.window(windowID: windowID, backToHistory: true).parent, .history)
        XCTAssertEqual(TerminalNavigationMenuLevel.window(windowID: windowID).parent, .windows)
        let layout = TerminalNavigationMenuLevel.layout(windowID: windowID, backToHistory: true)
        XCTAssertEqual(layout.parent, .window(windowID: windowID, backToHistory: true))
    }

    func testHistoryIsTheTopLevelAndTintsNoPart() {
        XCTAssertNil(TerminalNavigationMenuLevel.history.parent)
        let history = TerminalNavigationMenuLevel.history
        XCTAssertNil(history.titlePart(keeping: .window, openedAt: .windows, currentWindowID: nil))
        XCTAssertEqual(history.titlePart(keeping: .menu, openedAt: .history, currentWindowID: nil), .menu)
    }
}
