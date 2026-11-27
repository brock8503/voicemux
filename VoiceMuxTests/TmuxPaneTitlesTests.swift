import XCTest
@testable import VoiceMux

final class TmuxPaneTitlesTests: XCTestCase {
    func testParsesTmuxPaneTitlesByPane() {
        let reply = "%0\tbuild\n%12\tJFYPV7FM63\n%3\t\nnot-a-pane\tx\n%4\tname\twith tab\n"
        let titles = TmuxTerminalScreenAdapter.parsePaneTitles(reply)
        XCTAssertEqual(titles[TmuxPaneID(rawValue: 0)], "build")
        XCTAssertEqual(titles[TmuxPaneID(rawValue: 12)], "JFYPV7FM63")
        XCTAssertEqual(titles[TmuxPaneID(rawValue: 3)], "")
        XCTAssertEqual(titles[TmuxPaneID(rawValue: 4)], "name\twith tab")
        XCTAssertEqual(titles.count, 4)
    }

    func testAsksForEveryPaneInTheSession() {
        XCTAssertEqual(TmuxTerminalScreenAdapter.paneTitlesCommand, "list-panes -s -F '#{pane_id}\t#{pane_title}'")
    }
}
