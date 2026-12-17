import XCTest
@testable import VoiceMux

/// The UI tests' tmux server numbers windows and panes as tmux does with its `base-index` and `pane-base-index`
/// options: a new window takes the first free number from `base-index` up, and a pane's number counts from
/// `pane-base-index`. A real 3.8 server with windows 0 and 2 gave a new window 1; with `base-index 1` and windows 0, 1
/// and 3, 2; with `base-index 5` and window 0, 5; and with `pane-base-index 1`, a split window's panes 1 and 2.
final class SimulatedTmuxBaseIndexTests: XCTestCase {
    private func server(_ options: [String: String] = [:], indexes: [Int] = [0, 3]) -> SimulatedTmuxServer {
        var server = SimulatedTmuxServer(windows: indexes.enumerated().map { position, index in
            .init(id: UInt64(position), index: index, name: "window-\(index)", panes: [UInt64(position * 2)])
        })
        server.options = options
        return server
    }

    private func newWindowIndex(_ tmux: inout SimulatedTmuxServer) -> Int? {
        _ = tmux.answer("new-window")
        return tmux.windows.first { $0.id == tmux.activeWindow }?.index
    }

    func testANewWindowTakesTheFirstFreeNumber() {
        var tmux = server()
        XCTAssertEqual(newWindowIndex(&tmux), 1)
        XCTAssertEqual(newWindowIndex(&tmux), 2)
        XCTAssertEqual(newWindowIndex(&tmux), 4)
        XCTAssertEqual(tmux.windows.map(\.index), [0, 1, 2, 3, 4])
    }

    func testANewWindowTakesTheFirstFreeNumberFromTheBaseIndex() {
        var tmux = server(["base-index": "1"], indexes: [0, 1, 3])
        XCTAssertEqual(newWindowIndex(&tmux), 2)
        var high = server(["base-index": "5"], indexes: [0])
        XCTAssertEqual(newWindowIndex(&high), 5)
    }

    func testPaneNumbersCountFromThePaneBaseIndex() {
        var tmux = SimulatedTmuxServer(windows: [.init(id: 0, index: 1, name: "window-1", panes: [0, 1])])
        tmux.options = ["pane-base-index": "1"]
        let answer = tmux.answer(TmuxTerminalScreenAdapter.paneTitlesCommand)
        XCTAssertTrue(answer.contains("\n%0 1 1\t"), answer)
        XCTAssertTrue(answer.contains("\n%1 1 2\t"), answer)
    }

    func testPaneNumbersCountFromZeroWithoutTheOption() {
        var tmux = SimulatedTmuxServer(windows: [.init(id: 0, index: 0, name: "window-0", panes: [0, 1])])
        let answer = tmux.answer(TmuxTerminalScreenAdapter.paneTitlesCommand)
        XCTAssertTrue(answer.contains("\n%0 0 0\t"), answer)
        XCTAssertTrue(answer.contains("\n%1 0 1\t"), answer)
    }

    func testOptionsAloneMakeTheirWindowAtTheBaseIndex() {
        let tmux = SimulatedTmuxServer(environment: ["VOICEMUX_UI_TEST_TMUX_OPTIONS": #"{"base-index":"1"}"#])
        XCTAssertEqual(tmux?.windows.map(\.index), [1])
    }
}
