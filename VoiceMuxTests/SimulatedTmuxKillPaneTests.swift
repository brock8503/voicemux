import XCTest
@testable import VoiceMux

/// The UI tests' tmux server moves a window's active pane when that pane is killed, as tmux 3.8 does: to the pane
/// that was active before it, else the one before it, else the one after, with `%window-pane-changed` after the
/// window's `%layout-change`. Killing another pane leaves the active one, and says nothing of it.
final class SimulatedTmuxKillPaneTests: XCTestCase {
    private func server(panes: [UInt64] = [0, 1, 2]) -> SimulatedTmuxServer {
        SimulatedTmuxServer(windows: [.init(id: 0, index: 0, name: "window-0", panes: panes)])
    }

    private func active(_ tmux: SimulatedTmuxServer) -> UInt64 {
        tmux.activePane(of: tmux.windows[0])
    }

    func testKillingTheActivePaneGoesBackToThePaneActiveBeforeIt() throws {
        var tmux = server()
        _ = tmux.answer("select-pane -t %2")
        _ = tmux.answer("select-pane -t %1")

        let answer = tmux.answer("kill-pane -t %1")

        let layout = try XCTUnwrap(answer.range(of: "%layout-change @0 "), answer)
        let changed = try XCTUnwrap(answer.range(of: "%window-pane-changed @0 %2\n"), answer)
        XCTAssertLessThan(layout.lowerBound, changed.lowerBound, answer)
        XCTAssertEqual(active(tmux), 2)
    }

    func testEachKillGoesFurtherBackThroughTheActivePanes() {
        var tmux = server()
        _ = tmux.answer("select-pane -t %2")
        _ = tmux.answer("select-pane -t %1")
        _ = tmux.answer("kill-pane -t %1")

        let answer = tmux.answer("kill-pane -t %2")

        XCTAssertTrue(answer.contains("%window-pane-changed @0 %0\n"), answer)
        XCTAssertEqual(active(tmux), 0)
    }

    func testWithNoEarlierActivePaneTheOneBeforeTheKilledPaneTakesOver() {
        var tmux = server()
        tmux.activePanes[0] = 2

        let answer = tmux.answer("kill-pane -t %2")

        XCTAssertTrue(answer.contains("%window-pane-changed @0 %1\n"), answer)
        XCTAssertEqual(active(tmux), 1)
    }

    func testTheFirstPaneKilledWithNoEarlierActivePaneHandsOverToTheNextOne() {
        var tmux = server()

        let answer = tmux.answer("kill-pane -t %0")

        XCTAssertTrue(answer.contains("%window-pane-changed @0 %1\n"), answer)
        XCTAssertEqual(active(tmux), 1)
    }

    func testKillingAnotherPaneKeepsTheActivePaneAndSaysNothingOfIt() {
        var tmux = server()
        _ = tmux.answer("select-pane -t %1")

        let answer = tmux.answer("kill-pane -t %2")

        XCTAssertTrue(answer.contains("%layout-change @0 "), answer)
        XCTAssertFalse(answer.contains("%window-pane-changed"), answer)
        XCTAssertEqual(active(tmux), 1)
    }

    func testAKilledPaneIsNotGoneBackTo() {
        var tmux = server()
        _ = tmux.answer("select-pane -t %1")
        _ = tmux.answer("select-pane -t %2")
        _ = tmux.answer("kill-pane -t %1")

        let answer = tmux.answer("kill-pane -t %2")

        XCTAssertTrue(answer.contains("%window-pane-changed @0 %0\n"), answer)
    }
}
