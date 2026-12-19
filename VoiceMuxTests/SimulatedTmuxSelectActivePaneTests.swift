import XCTest
@testable import VoiceMux

/// The UI tests' tmux server answers `select-pane` as tmux 3.8 does: selecting the window's active pane returns at
/// once (cmd-select-pane.c, `if (wp == w->active)`), so a zoomed window stays zoomed and nothing is announced; another
/// pane without `-Z` unzooms it.
final class SimulatedTmuxSelectActivePaneTests: XCTestCase {
    private func zoomedServer() -> SimulatedTmuxServer {
        SimulatedTmuxServer(windows: [.init(id: 0, index: 0, name: "window-0", panes: [0, 1], zoomed: true)])
    }

    private func zoomFlag(_ tmux: inout SimulatedTmuxServer) -> [String] {
        tmux.answer("display-message -p -t @0 '#{window_zoomed_flag}'")
            .components(separatedBy: "\n").filter { !$0.isEmpty && !$0.hasPrefix("%") }
    }

    func testSelectingTheActivePaneKeepsTheZoomAndAnnouncesNothing() {
        var tmux = zoomedServer()
        let answer = tmux.answer("select-pane -t %0")
        XCTAssertFalse(answer.contains("%layout-change"), answer)
        XCTAssertFalse(answer.contains("%window-pane-changed"), answer)
        XCTAssertEqual(zoomFlag(&tmux), ["1"])
    }

    func testSelectingAnotherPaneWithoutZUnzooms() {
        var tmux = zoomedServer()
        let answer = tmux.answer("select-pane -t %1")
        XCTAssertTrue(answer.contains("%window-pane-changed @0 %1"), answer)
        XCTAssertEqual(zoomFlag(&tmux), ["0"])
    }
}
