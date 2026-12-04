import XCTest
@testable import VoiceMux

final class TmuxPaneTitlesTests: XCTestCase {
    func testParsesTmuxPaneTitlesByPane() {
        let reply = "%0\t\tzsh\tbuild\n%12\t1\tclaude\tJFYPV7FM63\n%3\t\tzsh\t\nnot-a-pane\t\tzsh\tx\n%4\t0\tvim\tname\twith tab\n"
        let titles = TmuxTerminalScreenAdapter.parsePaneTitles(reply)
        XCTAssertEqual(titles[TmuxPaneID(rawValue: 0)], "build")
        XCTAssertEqual(titles[TmuxPaneID(rawValue: 12)], "JFYPV7FM63")
        XCTAssertEqual(titles[TmuxPaneID(rawValue: 3)], "")
        XCTAssertEqual(titles[TmuxPaneID(rawValue: 4)], "name\twith tab")
        XCTAssertEqual(titles.count, 4)
    }

    func testParsesEachAgentPanesState() {
        let reply = "%0\t\tzsh\tzsh\n%1\t0\tzsh\ta\n%2\t1\tzsh\tb\n%3\t2\tzsh\tc\n%4\tx\tzsh\td\n"
        let states = TmuxTerminalScreenAdapter.parsePaneAgentStates(reply)
        XCTAssertEqual(states, [
            TmuxPaneID(rawValue: 1): .idle, TmuxPaneID(rawValue: 2): .working, TmuxPaneID(rawValue: 3): .needsAttention,
        ])
    }

    func testAsksForEveryPaneInTheSession() {
        XCTAssertEqual(
            TmuxTerminalScreenAdapter.paneTitlesCommand,
            "list-panes -s -F '#{pane_id}\t#{@agent_active}\t#{pane_current_command}\t#{pane_title}'"
        )
    }

    func testCommandUsesAppFormat() {
        XCTAssertEqual(
            TmuxTerminalScreenAdapter.paneTitlesCommand(appFormat: "#{@pane_app}"),
            "list-panes -s -F '#{pane_id}\t#{@agent_active}\t#{@pane_app}\t#{pane_title}'"
        )
        XCTAssertEqual(
            TmuxTerminalScreenAdapter.paneTitlesCommand(appFormat: nil), TmuxTerminalScreenAdapter.paneTitlesCommand
        )
    }

    func testCommandFallsBackOnSingleQuote() {
        XCTAssertEqual(
            TmuxTerminalScreenAdapter.paneTitlesCommand(appFormat: "#{?x,it's,no}"),
            TmuxTerminalScreenAdapter.paneTitlesCommand
        )
    }

    func testParsesFourFields() {
        let reply = "%7\t1\tclaude\ta\ttitle\twith\ttabs\n"
        XCTAssertEqual(TmuxTerminalScreenAdapter.parsePaneTitles(reply)[TmuxPaneID(rawValue: 7)], "a\ttitle\twith\ttabs")
        XCTAssertEqual(TmuxTerminalScreenAdapter.parsePaneApps(reply)[TmuxPaneID(rawValue: 7)], "claude")
    }

    func testAppValuesLowercased() {
        let reply = "%0\t\t  Claude \tx\n%1\t\tZSH\ty\n%2\t\t\tz\n"
        XCTAssertEqual(TmuxTerminalScreenAdapter.parsePaneApps(reply), [
            TmuxPaneID(rawValue: 0): "claude", TmuxPaneID(rawValue: 1): "zsh",
        ])
    }
}

@MainActor
final class TmuxPaneAppRefreshTests: XCTestCase {
    func testAppFormatReachesTheQueryAndPaneAppsFollowIt() async throws {
        let adapter = TmuxTerminalScreenAdapter()
        var commands: [String] = []
        adapter.paneTitlesQuery = { command in
            commands.append(command)
            return "%0\t\tClaude\tt\n"
        }
        adapter.appFormat = "#{@pane_app}"
        adapter.refreshPaneTitles()
        let refreshed = await waitUntil(timeout: 2) { adapter.paneApps[TmuxPaneID(rawValue: 0)] == "claude" }
        XCTAssertTrue(refreshed)
        XCTAssertEqual(commands.first, TmuxTerminalScreenAdapter.paneTitlesCommand(appFormat: "#{@pane_app}"))
    }

    func testPollingPicksUpACommandChangeInAPane() async throws {
        let adapter = TmuxTerminalScreenAdapter()
        var replies = ["%0\t\tzsh\tt\n"]
        var latest = "%0\t\tzsh\tt\n"
        adapter.paneTitlesQuery = { _ in
            if !replies.isEmpty { latest = replies.removeFirst() }
            return latest
        }
        adapter.paneAppPollInterval = .milliseconds(20)
        adapter.setPaneAppPolling(true)
        let first = await waitUntil(timeout: 2) { adapter.paneApps[TmuxPaneID(rawValue: 0)] == "zsh" }
        XCTAssertTrue(first)
        latest = "%0\t\tclaude\tt\n"
        let changed = await waitUntil(timeout: 2) { adapter.paneApps[TmuxPaneID(rawValue: 0)] == "claude" }
        XCTAssertTrue(changed, "a command change inside a pane is picked up without a topology change")
        adapter.setPaneAppPolling(false)
    }
}

@MainActor
private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    return condition()
}
