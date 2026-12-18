import XCTest
@testable import VoiceMux

/// A capture of the first pane holds the lost picture where `scrollbackOutput` printed it: after the scrollback's
/// numbered lines, with the lines the pane streamed since below it.
final class SimulatedTmuxLostPictureRowsTests: XCTestCase {
    func testLinesStreamedAfterTheLostPictureComeBelowIt() {
        var tmux = SimulatedTmuxServer(windows: [.init(id: 0, index: 0, name: "window-0", panes: [0])])
        tmux.scrollbackLines = 3
        tmux.lostPictureID = 23
        _ = tmux.streamLine()
        _ = tmux.streamLine()
        let rows = tmux.printedRows(of: 0)
        let picture = "\u{1b}[38;5;23m" + String(repeating: "\u{10EEEE}", count: 12) + "\u{1b}[39m"
        let expected = (1...3).map { "pane 0 line \($0)" } + ["$ kitty-img photo.png"]
            + Array(repeating: picture, count: 3) + (1...12).map { "after \($0)" }
            + ["pane 0 line 4", "pane 0 line 5"]
        XCTAssertEqual(rows, expected)
    }
}
