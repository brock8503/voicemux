import XCTest
@testable import VoiceMux

/// The UI tests' tmux server moves the border between side-by-side panes for a resize in one direction, as tmux
/// does, and says so with a `%layout-change`.
final class SimulatedTmuxResizeTests: XCTestCase {
    private func server() -> SimulatedTmuxServer {
        SimulatedTmuxServer(windows: [.init(id: 0, index: 0, name: "window-0", panes: [0, 1])])
    }

    private func layout(_ left: Int, _ right: Int) -> String {
        let body = "83x44,0,0{\(left)x44,0,0,0,\(right)x44,\(left + 1),0,1}"
        return SimulatedTmuxServer.checksum(body) + "," + body
    }

    func testResizingLeftAndRightMovesTheBorder() {
        var tmux = server()
        XCTAssertTrue(tmux.answer("resize-pane -t %0 -L 5").contains("%layout-change @0 \(layout(36, 46)) "))
        XCTAssertTrue(tmux.answer("resize-pane -t %1 -R 2").contains("%layout-change @0 \(layout(38, 44)) "))
        // Without a count tmux moves it one cell.
        XCTAssertTrue(tmux.answer("resize-pane -t %1 -L").contains("%layout-change @0 \(layout(37, 45)) "))
    }

    func testABorderStopsShortOfClosingAPane() {
        var tmux = server()
        XCTAssertTrue(tmux.answer("resize-pane -t %0 -L 100").contains("%layout-change @0 \(layout(1, 81)) "))
    }

    func testUpAndDownLeaveSideBySidePanesAsTheyAre() {
        var tmux = server()
        XCTAssertTrue(tmux.answer("resize-pane -t %0 -U 5").hasPrefix("%begin"))
    }
}
