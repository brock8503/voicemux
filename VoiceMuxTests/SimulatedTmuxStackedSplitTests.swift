import XCTest
@testable import VoiceMux

/// The UI tests' tmux server stacks panes for `split-window -v`, as tmux does: one above the other with a row between,
/// in a `[...]` layout, the upper one keeping the odd row. Under a `pane-border-status` line only the panes along that
/// edge of the window lose a row, as a real 3.8 server showed (voicemux-private reports/2026-12-17-fake-tmux-audit).
final class SimulatedTmuxStackedSplitTests: XCTestCase {
    private func server(panes: [UInt64] = [0]) -> SimulatedTmuxServer {
        SimulatedTmuxServer(windows: [.init(id: 0, index: 0, name: "window-0", panes: panes)])
    }

    private func layout(_ body: String) -> String {
        SimulatedTmuxServer.checksum(body) + "," + body
    }

    private func rows(of pane: UInt64, _ tmux: SimulatedTmuxServer) -> Int? {
        tmux.paneRecord(pane, in: tmux.windows[0]).split(separator: ";").dropFirst(2).first.flatMap { Int($0) }
    }

    func testASplitDownStacksTheNewPaneUnderTheTarget() {
        var tmux = server()
        let answer = tmux.answer("split-window -v -t %0")

        let body = "83x44,0,0[83x22,0,0,0,83x21,0,23,1]"
        XCTAssertTrue(answer.contains("%layout-change @0 \(layout(body)) "), answer)
        XCTAssertEqual(rows(of: 0, tmux), 22)
        XCTAssertEqual(rows(of: 1, tmux), 21)
        XCTAssertEqual(tmux.paneWidths, [0: 83, 1: 83])
    }

    func testASplitUpPutsTheNewPaneAboveTheTarget() {
        var tmux = server()
        let answer = tmux.answer("split-window -v -b -t %0")

        XCTAssertTrue(answer.contains("[83x22,0,0,1,83x21,0,23,0]"), answer)
    }

    func testASplitLeftPutsTheNewPaneBeforeTheTarget() {
        var tmux = server()
        let answer = tmux.answer("split-window -h -b -t %0")

        XCTAssertTrue(answer.contains("{41x44,0,0,1,41x44,42,0,0}"), answer)
    }

    func testABorderAlongTheTopTakesARowFromTheUpperPaneOnly() {
        var tmux = server()
        _ = tmux.answer("split-window -v -t %0")
        tmux.options["pane-border-status"] = "top"

        XCTAssertEqual(rows(of: 0, tmux), 21)
        XCTAssertEqual(rows(of: 1, tmux), 21, "the row between them becomes the lower pane's border")
    }

    func testABorderAlongTheBottomTakesARowFromTheLowerPaneOnly() {
        var tmux = server()
        _ = tmux.answer("split-window -v -t %0")
        tmux.options["pane-border-status"] = "bottom"

        XCTAssertEqual(rows(of: 0, tmux), 22)
        XCTAssertEqual(rows(of: 1, tmux), 20)
    }

    func testABorderTakesARowFromEverySideBySidePaneAndASinglePane() {
        var tmux = server(panes: [0, 1])
        tmux.options["pane-border-status"] = "top"
        XCTAssertEqual(rows(of: 0, tmux), 43)
        XCTAssertEqual(rows(of: 1, tmux), 43)

        var single = server()
        single.options["pane-border-status"] = "bottom"
        XCTAssertEqual(rows(of: 0, single), 43)
    }

    func testAZoomedStackedPaneFillsTheWindowLessItsBorder() {
        var tmux = server()
        _ = tmux.answer("split-window -v -t %0")
        let answer = tmux.answer("resize-pane -Z -t %1")
        tmux.options["pane-border-status"] = "bottom"

        XCTAssertTrue(answer.contains(" \(layout("83x44,0,0,1")) *Z"), answer)
        XCTAssertEqual(rows(of: 1, tmux), 43)
    }

    func testUpAndDownMoveTheBorderBetweenStackedPanes() {
        var tmux = server()
        _ = tmux.answer("split-window -v -t %0")

        XCTAssertTrue(tmux.answer("resize-pane -t %0 -D 3").contains("[83x25,0,0,0,83x18,0,26,1]"))
        XCTAssertTrue(tmux.answer("resize-pane -t %1 -U 5").contains("[83x20,0,0,0,83x23,0,21,1]"))
        XCTAssertTrue(tmux.answer("resize-pane -t %1 -L 2").hasPrefix("%begin"), "left and right leave stacked panes")
    }

    func testALaterSplitKeepsTheWindowsArrangement() {
        var tmux = server()
        _ = tmux.answer("split-window -v -t %0")
        let answer = tmux.answer("split-window -h -t %1")

        // The fake has no nested layouts: a window's first split decides how all its panes sit.
        XCTAssertTrue(answer.contains("83x44,0,0[83x14,0,0,0,83x14,0,15,1,83x14,0,30,2]"), answer)
    }
}
