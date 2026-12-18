import XCTest
@testable import VoiceMux

/// The UI tests' tmux server ends each `%layout-change` with the window's flags as tmux 3.8 prints them: `*` for the
/// window on screen, `-` for the one before it, nothing for any other, then `Z` when it's zoomed. A real server with
/// windows @0, @1 and @2, on @2 after @1, sent `Z` and then nothing (a trailing space) for @0, and `-Z` for @2 once
/// @1 was selected.
final class SimulatedTmuxLayoutFlagsTests: XCTestCase {
    private func server() -> SimulatedTmuxServer {
        var tmux = SimulatedTmuxServer(windows: [
            .init(id: 0, index: 0, name: "window-0", panes: [0, 1]),
            .init(id: 1, index: 1, name: "window-1", panes: [2]),
            .init(id: 2, index: 2, name: "window-2", panes: [3, 4])
        ])
        _ = tmux.answer("select-window -t @1")
        _ = tmux.answer("select-window -t @2")
        return tmux
    }

    /// The flags of the answer's `%layout-change` for `window`: what follows its last space.
    private func flags(in answer: String, of window: UInt64) -> [String] {
        answer.components(separatedBy: "\n").filter { $0.hasPrefix("%layout-change @\(window) ") }
            .compactMap { $0.components(separatedBy: " ").last }
    }

    func testTheWindowOnScreenIsStarred() {
        var tmux = server()
        XCTAssertEqual(flags(in: tmux.answer("resize-pane -Z -t %4"), of: 2), ["*Z"])
        XCTAssertEqual(flags(in: tmux.answer("resize-pane -Z -t %4"), of: 2), ["*"])
    }

    func testAWindowNeitherOnScreenNorLastHasNoFlagButItsZoom() {
        var tmux = server()
        XCTAssertEqual(flags(in: tmux.answer("resize-pane -Z -t %1"), of: 0), ["Z"])
        XCTAssertEqual(flags(in: tmux.answer("resize-pane -Z -t %1"), of: 0), [""])
    }

    func testTheLastWindowIsMarkedWithADash() {
        var tmux = server()
        _ = tmux.answer("select-window -t @1")
        XCTAssertEqual(flags(in: tmux.answer("resize-pane -Z -t %4"), of: 2), ["-Z"])
        XCTAssertEqual(flags(in: tmux.answer("resize-pane -Z -t %4"), of: 2), ["-"])
    }

    /// tmux keeps the windows shown before in order: with the last one killed, the one before it is last.
    func testAKilledLastWindowLeavesTheOneBeforeItLast() {
        var tmux = server()
        _ = tmux.answer("kill-window -t @1")
        XCTAssertEqual(flags(in: tmux.answer("resize-pane -Z -t %1"), of: 0), ["-Z"])
    }
}
