import XCTest
@testable import VoiceMux

/// The UI tests' tmux server sizes a pane for `resize-pane -x`, or `-y` when its panes are stacked, as tmux does: the
/// border moves so the pane is that many cells across, and stops a cell short of closing either pane. A real 3.8
/// server, 80x24, gave a left pane 30 of 80 for `-x 30`, a right one 20, and 1 for `-x 0` or `-x 200`.
final class SimulatedTmuxResizeToTests: XCTestCase {
    private func server() -> SimulatedTmuxServer {
        SimulatedTmuxServer(windows: [.init(id: 0, index: 0, name: "window-0", panes: [0, 1])])
    }

    private func layout(_ body: String) -> String {
        SimulatedTmuxServer.checksum(body) + "," + body
    }

    private func sideBySide(_ left: Int, _ right: Int) -> String {
        layout("83x44,0,0{\(left)x44,0,0,0,\(right)x44,\(left + 1),0,1}")
    }

    func testALeftPaneTakesTheWidthItIsGiven() {
        var tmux = server()
        let answer = tmux.answer("resize-pane -t %0 -x 30")
        XCTAssertTrue(answer.contains("%layout-change @0 \(sideBySide(30, 52)) "), answer)
    }

    func testARightPaneTakesTheWidthItIsGivenFromTheLeft() {
        var tmux = server()
        let answer = tmux.answer("resize-pane -t %1 -x 20")
        XCTAssertTrue(answer.contains("%layout-change @0 \(sideBySide(62, 20)) "), answer)
    }

    func testAWidthPastEitherEdgeLeavesTheOtherPaneOneCell() {
        var tmux = server()
        XCTAssertTrue(tmux.answer("resize-pane -t %0 -x 200").contains("%layout-change @0 \(sideBySide(81, 1)) "))
        XCTAssertTrue(tmux.answer("resize-pane -t %0 -x 0").contains("%layout-change @0 \(sideBySide(1, 81)) "))
    }

    func testAHeightLeavesSideBySidePanesAsTheyAre() {
        var tmux = server()
        let answer = tmux.answer("resize-pane -t %0 -y 5")
        XCTAssertTrue(answer.hasPrefix("%begin"), answer)
        XCTAssertEqual(tmux.paneWidths, [0: 41, 1: 41])
    }

    func testAStackedPaneTakesTheHeightItIsGiven() {
        var tmux = SimulatedTmuxServer(windows: [.init(id: 0, index: 0, name: "window-0", panes: [0])])
        _ = tmux.answer("split-window -v -t %0")
        let answer = tmux.answer("resize-pane -t %1 -y 7")
        XCTAssertTrue(answer.contains("%layout-change @0 \(layout("83x44,0,0[83x36,0,0,0,83x7,0,37,1]")) "), answer)
        XCTAssertTrue(tmux.answer("resize-pane -t %1 -x 7").hasPrefix("%begin"), "a width moved a stacked border")
    }
}
