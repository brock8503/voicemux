import XCTest
@testable import VoiceMux

/// tmux keeps every pane at least a column wide. A window with more side-by-side panes than its client's width holds
/// stays as wide as they need, wider than the client, as it does for a wider second client.
final class SimulatedTmuxNarrowPanesTests: XCTestCase {
    private func server(panes: Int) -> SimulatedTmuxServer {
        var tmux = SimulatedTmuxServer(windows: [
            .init(id: 0, index: 0, name: "window-0", panes: (0..<UInt64(panes)).map { $0 })
        ])
        tmux.followsClientSize = true
        return tmux
    }

    func testFifteenPanesInANarrowClientAreEachAColumnWide() {
        var tmux = server(panes: 15)
        let change = tmux.answer("refresh-client -C 20x30")

        XCTAssertEqual(Set(tmux.paneWidths.values), [1], "\(tmux.paneWidths)")
        let cells = (0..<15).map { "1x30,\($0 * 2),0,\($0)" }.joined(separator: ",")
        let body = "29x30,0,0{\(cells)}"
        XCTAssertTrue(change.contains("%layout-change @0 \(SimulatedTmuxServer.checksum(body)),\(body) "), change)
    }

    func testAZoomedPaneFillsTheWiderWindow() {
        var tmux = server(panes: 15)
        _ = tmux.answer("refresh-client -C 20x30")
        let change = tmux.answer("resize-pane -Z -t %3")

        let body = "29x30,0,0,3"
        XCTAssertTrue(change.contains(" \(SimulatedTmuxServer.checksum(body)),\(body) *Z"), change)
        XCTAssertEqual(tmux.paneWidths[3], 29)
    }

    func testPanesThatFitShareTheClientsWidth() {
        var tmux = server(panes: 3)
        _ = tmux.answer("refresh-client -C 20x30")

        XCTAssertEqual(tmux.paneWidths, [0: 6, 1: 6, 2: 6])
    }
}
