import XCTest
@testable import VoiceMux

/// The UI tests' tmux server answers like tmux, so windows and panes can change under them.
final class SimulatedTmuxServerTests: XCTestCase {
    private func server() -> SimulatedTmuxServer {
        SimulatedTmuxServer(windows: [
            .init(id: 0, index: 0, name: "window-0", panes: [0, 1]),
            .init(id: 1, index: 3, name: "logs", panes: [4]),
        ])
    }

    func testLayoutChecksumMatchesTmux() {
        // The checksums in the attach transcript and controller tests, which tmux wrote.
        XCTAssertEqual(SimulatedTmuxServer.checksum("83x44,0,0,0"), "b7dd")
        XCTAssertEqual(SimulatedTmuxServer.checksum("83x44,0,0{41x44,0,0,1,41x44,42,0,2}"), "9c1f")
    }

    func testEachCommandOfALineGetsItsOwnReply() {
        var tmux = server()
        let answer = tmux.answer("display-message -p '#{version}' ; capture-pane -p -t %0")
        XCTAssertEqual(answer, "%begin 1 2 1\n3.1\n%end 1 2 1\n%begin 1 3 1\n%end 1 3 1\n")
    }

    func testListsWindowsAndIndexes() {
        var tmux = server()
        let windows = tmux.answer("list-windows -F '#{session_id} #{window_id} #{window_active} #{pane_id} #{window_width} #{window_height} #{window_layout} #{window_visible_layout} #{window_name}'")
        let split = SimulatedTmuxServer.checksum("83x44,0,0{41x44,0,0,0,41x44,42,0,1}") + ",83x44,0,0{41x44,0,0,0,41x44,42,0,1}"
        XCTAssertTrue(windows.contains("$42 @0 1 %0 83 44 \(split) \(split) window-0\n"), windows)
        XCTAssertTrue(windows.contains("$42 @1 0 %4 83 44 "), windows)
        XCTAssertTrue(tmux.answer("list-windows -F '#{window_id} #{window_index}'").contains("@0 0\n@1 3\n"))
    }

    func testPaneTitlesNameEveryPaneItsShell() {
        var tmux = server()
        let answer = tmux.answer(TmuxTerminalScreenAdapter.paneTitlesCommand)
        XCTAssertEqual(answer, "%begin 1 2 1\n%0\t\tzsh\n%1\t\tzsh\n%4\t\tzsh\n%end 1 2 1\n")
        let reply = "%0\t\tzsh\n%1\t\tzsh\n%4\t\tzsh\n"
        XCTAssertEqual(TmuxTerminalScreenAdapter.parsePaneTitles(reply).count, 3)
        XCTAssertEqual(TmuxTerminalScreenAdapter.parsePaneTitles(reply)[TmuxPaneID(rawValue: 0)], "zsh")
        XCTAssertTrue(TmuxTerminalScreenAdapter.parsePaneAgentStates(reply).isEmpty)
    }

    func testPaneMetadataNamesEachPanesCommandAndFolder() {
        var tmux = server()
        let answer = tmux.answer("list-panes -t @0 -F '#{pane_id};#{pane_current_command};#{pane_current_path}'")
        XCTAssertEqual(answer, "%begin 1 2 1\n%0;zsh;/home/demo\n%1;zsh;/home/demo\n%end 1 2 1\n")
    }

    func testNewWindowIsAddedAndShown() {
        var tmux = server()
        let answer = tmux.answer("new-window -n 'tests'")
        XCTAssertTrue(answer.hasPrefix("%window-add @2\n%session-window-changed $42 @2\n%begin"), answer)
        XCTAssertEqual(tmux.windows.last?.name, "tests")
        XCTAssertEqual(tmux.windows.last?.index, 4)
        XCTAssertEqual(tmux.windows.last?.panes, [5])
        XCTAssertEqual(tmux.activeWindow, 2)
    }

    func testKillingAPaneRelaysTheWindowOrClosesIt() {
        var tmux = server()
        XCTAssertTrue(tmux.answer("kill-pane -t %1").hasPrefix("%layout-change @0 b7dd,83x44,0,0,0 b7dd,83x44,0,0,0 *\n"))
        let closed = tmux.answer("kill-pane -t %0")
        XCTAssertTrue(closed.hasPrefix("%window-close @0\n%session-window-changed $42 @1\n"), closed)
        XCTAssertEqual(tmux.activeWindow, 1)
    }

    func testSelectingAPaneInAnotherWindowShowsThatWindow() {
        var tmux = server()
        XCTAssertTrue(tmux.answer("select-window -t @1").hasPrefix("%session-window-changed $42 @1\n"))
        XCTAssertTrue(tmux.answer("select-pane -t %1").hasPrefix("%session-window-changed $42 @0\n%window-pane-changed @0 %1\n"))
    }

    func testZoomingShowsOnlyThePaneAndSelectingWithZKeepsIt() {
        var tmux = server()
        let split = SimulatedTmuxServer.checksum("83x44,0,0{41x44,0,0,0,41x44,42,0,1}") + ",83x44,0,0{41x44,0,0,0,41x44,42,0,1}"
        let onFirst = SimulatedTmuxServer.checksum("83x44,0,0,0") + ",83x44,0,0,0"
        let onSecond = SimulatedTmuxServer.checksum("83x44,0,0,1") + ",83x44,0,0,1"

        let zoom = tmux.answer("resize-pane -t %0 ; resize-pane -Z -t %0")
        XCTAssertTrue(zoom.contains("%layout-change @0 \(split) \(onFirst) *Z\n"), zoom)
        XCTAssertTrue(tmux.answer("list-windows -F '#{window_id} #{window_zoomed_flag} '").contains("@0 1 \n"))
        XCTAssertTrue(tmux.answer("list-panes -t @0").contains("%0;83;44;"))

        let moved = tmux.answer("select-pane -Z -t %1")
        XCTAssertTrue(moved.contains("%window-pane-changed @0 %1\n%layout-change @0 \(split) \(onSecond) *Z\n"), moved)
        XCTAssertTrue(tmux.answer("list-panes -t @0").contains("%1;83;44;"))

        let unzoomed = tmux.answer("select-pane -t %0")
        XCTAssertTrue(unzoomed.contains("%layout-change @0 \(split) \(split) *\n"), unzoomed)
        XCTAssertTrue(tmux.answer("list-windows -F '#{window_id} #{window_zoomed_flag} '").contains("@0 0 \n"))
    }

    func testAWindowOfOnePaneDoesNotZoom() {
        var tmux = server()
        XCTAssertFalse(tmux.answer("resize-pane -Z -t %4").contains("%layout-change"))
        XCTAssertTrue(tmux.answer("list-windows -F '#{window_id} #{window_zoomed_flag} '").contains("@1 0 \n"))
    }
}
