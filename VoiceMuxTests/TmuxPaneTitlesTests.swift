import XCTest
@testable import VoiceMux

final class TmuxPaneTitlesTests: XCTestCase {
    func testParsesTmuxPaneTitlesByPane() {
        let reply = "%0\t\tbuild\n%12\t1\tJFYPV7FM63\n%3\t\t\nnot-a-pane\t\tx\n%4\t0\tname\twith tab\n"
        let titles = TmuxTerminalScreenAdapter.parsePaneTitles(reply)
        XCTAssertEqual(titles[TmuxPaneID(rawValue: 0)], "build")
        XCTAssertEqual(titles[TmuxPaneID(rawValue: 12)], "JFYPV7FM63")
        XCTAssertEqual(titles[TmuxPaneID(rawValue: 3)], "")
        XCTAssertEqual(titles[TmuxPaneID(rawValue: 4)], "name\twith tab")
        XCTAssertEqual(titles.count, 4)
    }

    func testParsesEachAgentPanesState() {
        let reply = "%0\t\tzsh\n%1\t0\ta\n%2\t1\tb\n%3\t2\tc\n%4\tx\td\n"
        let states = TmuxTerminalScreenAdapter.parsePaneAgentStates(reply)
        XCTAssertEqual(states, [
            TmuxPaneID(rawValue: 1): .idle, TmuxPaneID(rawValue: 2): .working, TmuxPaneID(rawValue: 3): .needsAttention,
        ])
    }

    func testAsksForEveryPaneInTheSession() {
        XCTAssertEqual(
            TmuxTerminalScreenAdapter.paneTitlesCommand, "list-panes -s -F '#{pane_id}\t#{@agent_active}\t#{pane_title}'"
        )
    }

    func testPaneIndicatorShowsFocusAndAgent() {
        XCTAssertNil(TerminalNavigationIndicator.forPane(isFocused: false, agent: nil))
        XCTAssertEqual(TerminalNavigationIndicator.forPane(isFocused: true, agent: nil), .pane(isFocused: true, agent: nil))
        XCTAssertEqual(TerminalNavigationIndicator.forPane(isFocused: false, agent: .idle), .pane(isFocused: false, agent: .idle))
    }
}
