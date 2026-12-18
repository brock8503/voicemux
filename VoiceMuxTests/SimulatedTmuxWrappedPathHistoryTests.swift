import XCTest
@testable import VoiceMux

/// A wrapped path with scrollback lines: the first pane prints the numbered lines, then the path's copies, and
/// `capture-pane` gives back the same rows, so a reattach draws what the stream drew.
final class SimulatedTmuxWrappedPathHistoryTests: XCTestCase {
    private static let oneWindow = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
    /// Longer than the windows' 83 columns, so each copy wraps onto a second row.
    private static let path = "/home/demo/projects/voicemux/VoiceMuxApp/Sources/Preview/Components/Sheets/Drawer"
        + "/TerminalPreviewWrappedPathFixture.swift"

    private func server(lines: Int) throws -> SimulatedTmuxServer {
        try XCTUnwrap(SimulatedTmuxServer(environment: [
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": Self.oneWindow,
            "VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES": String(lines),
            "VOICEMUX_UI_TEST_TMUX_WRAPPED_PATH": Self.path
        ]))
    }

    func testTheNumberedLinesComeBeforeThePathsCopies() throws {
        let tmux = try server(lines: 3)
        let numbered = (1...3).map { tmux.line($0, of: 0) + "\\015\\012" }.joined()
        let output = tmux.scrollbackOutput
        XCTAssertTrue(output.hasPrefix("%output %0 " + numbered + Self.path + "\\015\\012"), output)
        XCTAssertFalse(output.dropFirst(("%output %0 " + numbered).count).contains("line"), "a line after the path")
    }

    func testWithNoLinesOnlyThePathPrints() throws {
        let tmux = try server(lines: 0)
        XCTAssertTrue(tmux.scrollbackOutput.hasPrefix("%output %0 " + Self.path + "\\015\\012"))
    }

    func testTheCapturesHistoryHasTheLinesThenThePathsRows() throws {
        let tmux = try server(lines: 60)
        let captured = tmux.capture(["capture-pane", "-p", "-t", "%0", "-S", "-"])
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let head = String(Self.path.prefix(tmux.columns))
        let tail = String(Self.path.dropFirst(tmux.columns))
        let copies = (tmux.rows - 1) / 2
        let expected = (1...60).map { tmux.line($0, of: 0) }
            + Array(Array(repeating: [head, tail], count: copies).joined()) + [""]
        XCTAssertEqual(Array(captured.dropLast()), expected)
        XCTAssertEqual(tmux.printedRows(of: 0).count, 60 + 2 * copies)
    }
}
