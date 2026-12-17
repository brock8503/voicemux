import XCTest
@testable import VoiceMux

/// The UI tests' tmux server refuses to split a pane under 3 cells along the split, as tmux 3.8 does, with its
/// `no space for a new pane` in an `%error` block and nothing changed: a real 3.8 server, 12x7, refused the third
/// `split-window -h` (panes 6, 2 and 2 wide) and the third `-v` under it (3, 1 and 1 high).
final class SimulatedTmuxNoSpaceTests: XCTestCase {
    private func server(columns: Int, rows: Int) -> SimulatedTmuxServer {
        var tmux = SimulatedTmuxServer(windows: [.init(id: 0, index: 0, name: "window-0", panes: [0])])
        tmux.columns = columns
        tmux.rows = rows
        return tmux
    }

    /// Splits the active pane until the server refuses, at most `limit` times; the answers in order.
    private func splitUntilRefused(_ tmux: inout SimulatedTmuxServer, _ flag: String, limit: Int = 12) -> [String] {
        var answers: [String] = []
        while answers.count < limit {
            answers.append(tmux.answer("split-window \(flag)"))
            if answers.last?.contains("%error") == true { break }
        }
        return answers
    }

    func testANarrowPaneRefusesASideBySideSplitAsTmuxDoes() throws {
        var tmux = server(columns: 12, rows: 7)
        let answers = splitUntilRefused(&tmux, "-h")
        let refused = try XCTUnwrap(answers.last)

        XCTAssertTrue(refused.hasSuffix("no space for a new pane\n%error 1 \(answers.count + 1) 1\n"), refused)
        XCTAssertTrue(refused.hasPrefix("%begin 1 \(answers.count + 1) 1\n"), "no notifications before it: \(refused)")
        XCTAssertLessThan(answers.count, 12, "the server never refused")
    }

    func testAShortPaneRefusesASplitDownAsTmuxDoes() throws {
        var tmux = server(columns: 12, rows: 7)
        let answers = splitUntilRefused(&tmux, "-v")

        XCTAssertTrue(try XCTUnwrap(answers.last).contains("no space for a new pane\n%error"), answers.joined())
        XCTAssertLessThan(answers.count, 7, "the server never refused")
    }

    func testARefusedSplitLeavesThePanesAsTheyWere() {
        var tmux = server(columns: 12, rows: 7)
        _ = splitUntilRefused(&tmux, "-h")
        let panes = tmux.windows[0].panes
        let active = tmux.activePanes[0]

        _ = tmux.answer("split-window -h")

        XCTAssertEqual(tmux.windows[0].panes, panes)
        XCTAssertEqual(tmux.activePanes[0], active)
    }

    func testEveryPaneStaysAtLeastOneCellWide() {
        var tmux = server(columns: 12, rows: 7)
        _ = splitUntilRefused(&tmux, "-h")

        XCTAssertTrue(tmux.paneWidths.values.allSatisfy { $0 >= 1 }, "\(tmux.paneWidths)")
        XCTAssertEqual(tmux.windowColumns(of: tmux.windows[0]), 12, "the window grew to fit the panes")
    }

    func testAPaneThreeCellsWideStillSplits() {
        var tmux = server(columns: 3, rows: 7)

        let answer = tmux.answer("split-window -h")

        XCTAssertFalse(answer.contains("%error"), answer)
        XCTAssertEqual(tmux.windows[0].panes.count, 2)
    }

    func testAPaneTwoCellsWideRefuses() {
        var tmux = server(columns: 2, rows: 7)

        let answer = tmux.answer("split-window -h")

        XCTAssertTrue(answer.contains("no space for a new pane\n%error"), answer)
        XCTAssertEqual(tmux.windows[0].panes, [0])
    }

    func testTheNextCommandAfterARefusalIsAnsweredAsUsual() {
        var tmux = server(columns: 2, rows: 7)
        _ = tmux.answer("split-window -h")

        let answer = tmux.answer("display-message -p ok")

        XCTAssertFalse(answer.contains("%error"), answer)
    }
}
