import XCTest
@testable import VoiceMux

/// The UI tests' tmux server keeps a window's user options, as VoiceMux marks its zooms and the user's pinch choice
/// on the window, and reads them back in the formats the app asks with. A tmux 3.8 server with windows @0 (two
/// panes) and @1 (one) answered each of these; an empty field still prints, so a line can end in spaces.
final class SimulatedTmuxZoomMarksTests: XCTestCase {
    private let owner = TmuxZoomOwner(serverID: UUID(uuidString: "00000000-0000-0000-0000-0000000000AB")!)
    private let other = TmuxZoomOwner(serverID: UUID(uuidString: "00000000-0000-0000-0000-0000000000CD")!)
    private let first = TmuxWindowID(0)

    private func server() -> SimulatedTmuxServer {
        SimulatedTmuxServer(windows: [
            .init(id: 0, index: 0, name: "window-0", panes: [0, 1]),
            .init(id: 1, index: 1, name: "window-1", panes: [2])
        ])
    }

    /// The lines of the answer's reply block.
    private func output(_ answer: String) -> [String] {
        answer.components(separatedBy: "\n").filter { !$0.isEmpty && !$0.hasPrefix("%") }
    }

    func testAClaimMarksAWindowItIsAboutToZoom() {
        var tmux = server()
        _ = tmux.answer(owner.claimCommand(windowID: first))
        _ = tmux.answer("resize-pane -Z -t %0")
        XCTAssertEqual(output(tmux.answer(owner.readbackCommand(windowID: first))), ["@0 1 \(owner.id)"])
    }

    func testAClaimLeavesAZoomedWindowsMarkAndAOnePaneWindowUnmarked() {
        var tmux = server()
        _ = tmux.answer(owner.claimCommand(windowID: first))
        _ = tmux.answer("resize-pane -Z -t %0")
        _ = tmux.answer(other.claimCommand(windowID: first))
        _ = tmux.answer(owner.claimCommand(windowID: TmuxWindowID(1)))
        XCTAssertEqual(output(tmux.answer(owner.readbackCommand(windowID: first))), ["@0 1 \(owner.id)"])
        XCTAssertEqual(output(tmux.answer(owner.readbackCommand(windowID: TmuxWindowID(1)))), ["@1 0 "])
    }

    func testForgettingKeepsTheMarkWhileZoomedAndClearsItOnceUnzoomed() {
        var tmux = server()
        _ = tmux.answer(owner.claimCommand(windowID: first))
        _ = tmux.answer("resize-pane -Z -t %0")
        _ = tmux.answer(owner.forgetCommand(windowID: first))
        XCTAssertEqual(output(tmux.answer(owner.readbackCommand(windowID: first))), ["@0 1 \(owner.id)"])
        _ = tmux.answer("resize-pane -t %0")
        _ = tmux.answer(other.forgetCommand(windowID: first))
        XCTAssertEqual(output(tmux.answer(owner.readbackCommand(windowID: first))), ["@0 0 \(owner.id)"])
        _ = tmux.answer(owner.forgetCommand(windowID: first))
        XCTAssertEqual(output(tmux.answer(owner.readbackCommand(windowID: first))), ["@0 0 "])
    }

    /// The marks query prints all four fields of every window, so an empty owner or choice leaves its space.
    func testTheMarksQueryPrintsEmptyFieldsAsSpaces() {
        var tmux = server()
        _ = tmux.answer(owner.claimCommand(windowID: first))
        _ = tmux.answer(TmuxZoomOwner.choiceCommand(windowID: TmuxWindowID(1), zoomedIn: false))
        XCTAssertEqual(output(tmux.answer(TmuxZoomOwner.marksQuery)), ["@0 0 \(owner.id) ", "@1 0  out"])
        _ = tmux.answer("set-option -w -t @0 \(TmuxZoomOwner.optionName) ''")
        XCTAssertEqual(output(tmux.answer(TmuxZoomOwner.marksQuery)), ["@0 0  ", "@1 0  out"])
    }
}
