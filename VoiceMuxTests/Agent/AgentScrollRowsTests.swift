import XCTest
@testable import VoiceMux

/// `scroll_terminal`'s find counts the screen rows below the line it finds, as the viewport counts them: a wrapped
/// line is a row per screen width, and the blank rows under the prompt count too. A joined or trimmed capture
/// counts fewer and leaves the line off screen.
final class AgentScrollRowsTests: XCTestCase {
    func testTheCaptureKeepsWrappedRowsAndBlankRows() {
        XCTAssertEqual(AgentScroll.captureCommand(pane: "%3", lines: 500), "capture-pane -p -t %3 -S -500")
        XCTAssertEqual(
            AgentScroll.sizeCommand(pane: "%3"), "display-message -p -t %3 '#{history_size} #{pane_height}'"
        )
    }

    /// After `clear`: the match, a long line tmux wrapped onto three rows, the prompt, then blank rows to the
    /// screen's bottom. The match is 3 + 1 + 6 rows above the bottom, not the 2 lines a joined, trimmed capture
    /// counts.
    func testRowsBelowTheMatchCountWrappedAndBlankRows() throws {
        let screen = ["needle here", "aaaa", "bbbb", "cccc", "$"] + Array(repeating: "", count: 6)
        let capture = screen.map { $0 + "\n" }.joined()
        let rows = AgentScroll.screenRows(capture: capture, size: "0 11", lines: 500)
        XCTAssertEqual(rows, screen)
        let found = try XCTUnwrap(AgentScroll.find("needle", in: rows, pageRows: 4))
        XCTAssertEqual(found.rowsAboveBottom, 10 - 2)
        XCTAssertEqual(found.line, "needle here")
    }

    /// The reply's last line break may or may not be there: the size says how many rows tmux sent.
    func testTheRowCountFollowsTheSize() {
        XCTAssertEqual(AgentScroll.screenRows(capture: "a\nb\n\n\n", size: "1 3", lines: 500), ["a", "b", "", ""])
        XCTAssertEqual(AgentScroll.screenRows(capture: "a\nb\n\n", size: "1 3", lines: 500), ["a", "b", "", ""])
        XCTAssertEqual(AgentScroll.screenRows(capture: "a\nb\n", size: "0 2", lines: 500), ["a", "b"])
        // History past the lines asked for isn't sent.
        XCTAssertEqual(AgentScroll.screenRows(capture: "a\nb\nc\n", size: "900 1", lines: 2), ["a", "b", "c"])
        // A size it can't read, or one output changed since: the rows as sent, less the reply's last line break.
        XCTAssertEqual(AgentScroll.screenRows(capture: "a\nb\n", size: "", lines: 500), ["a", "b"])
        XCTAssertEqual(AgentScroll.screenRows(capture: "a\n\n", size: "40 40", lines: 500), ["a", ""])
    }

    /// Text tmux wrapped across two rows is still found, at the row it starts on.
    func testFindsTextSplitAcrossAWrap() throws {
        let rows = ["one", "error: disk fu", "ll on /var", "$", ""]
        let found = try XCTUnwrap(AgentScroll.find("disk full", in: rows, pageRows: 2))
        XCTAssertEqual(found.rowsAboveBottom, 3 - 1)
        XCTAssertEqual(found.line, "error: disk full on /var")
    }
}
