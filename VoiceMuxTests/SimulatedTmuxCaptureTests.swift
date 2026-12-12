import XCTest
@testable import VoiceMux

/// The simulated server's `capture-pane` reads as tmux's does: `-S -N` with no `-E` is N history lines and then the
/// screen, which is what `read_pane` and `scroll_terminal`'s find ask for.
final class SimulatedTmuxCaptureTests: XCTestCase {
    private static let oneWindow = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#

    private func server(lines: Int) throws -> SimulatedTmuxServer {
        try XCTUnwrap(SimulatedTmuxServer(environment: [
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": Self.oneWindow,
            "VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES": String(lines)
        ]))
    }

    func testAStartWithNoEndIsHistoryThenTheScreen() throws {
        let tmux = try server(lines: 200)
        let onScreen = tmux.rows - 1
        let captured = tmux.capture(["capture-pane", "-p", "-J", "-t", "%0", "-S", "-30"])
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        XCTAssertEqual(captured.first, "pane 0 line \(200 - onScreen - 29)")
        XCTAssertTrue(captured.contains("pane 0 line 200"))
        XCTAssertEqual(captured.filter { $0.hasPrefix("pane 0 line") }.count, 30 + onScreen)
    }

    func testAPlainCaptureIsStillTheScreen() throws {
        let tmux = try server(lines: 200)
        let captured = tmux.capture(["capture-pane", "-p", "-t", "%0"])
        XCTAssertEqual(captured.split(separator: "\n").first.map(String.init), "pane 0 line \(200 - tmux.rows + 2)")
    }
}
