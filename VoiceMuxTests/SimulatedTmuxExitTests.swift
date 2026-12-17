import XCTest
@testable import VoiceMux

/// The UI tests' tmux server ends its client as tmux 3.8 does when the session it is attached to goes: killed by
/// `kill-session`, or with its last pane or window. The command's reply comes first, then `%exit`, and the transport
/// closes. Killing another session, or a pane or window with others left, leaves the client attached.
final class SimulatedTmuxExitTests: XCTestCase {
    private func server(_ windows: [SimulatedTmuxServer.Window] = [
        .init(id: 0, index: 0, name: "window-0", panes: [0])
    ]) -> SimulatedTmuxServer {
        SimulatedTmuxServer(windows: windows)
    }

    private func assertExits(_ line: String, on tmux: SimulatedTmuxServer, file: StaticString = #filePath,
                             lineNumber: UInt = #line) {
        var tmux = tmux
        let answer = tmux.answer(line)
        XCTAssertTrue(answer.hasSuffix("%end 1 2 1\n%exit\n"), "\(line): \(answer)", file: file, line: lineNumber)
        XCTAssertTrue(tmux.exited, line, file: file, line: lineNumber)
    }

    func testKillSessionWithNoTargetEndsTheClientAfterItsReply() {
        assertExits("kill-session", on: server())
    }

    func testKillingTheAttachedSessionByItsIDOrExactNameEndsTheClient() {
        assertExits("kill-session -t '$42'", on: server())
        assertExits("kill-session -t '=main'", on: server())
        assertExits("kill-session -t 'main'", on: server())
    }

    func testKillingAnotherSessionLeavesTheClientAttached() {
        var tmux = server()
        let answer = tmux.answer("kill-session -t '=other'")

        XCTAssertFalse(answer.contains("%exit"), answer)
        XCTAssertFalse(tmux.exited)
    }

    func testKillingTheLastPaneEndsTheClientWithNoWindowClose() {
        var tmux = server()
        let answer = tmux.answer("kill-pane -t %0")

        XCTAssertEqual(answer, "%begin 1 2 1\n%end 1 2 1\n%exit\n")
        XCTAssertTrue(tmux.exited)
    }

    func testKillingTheLastWindowEndsTheClient() {
        assertExits("kill-window -t @0", on: server())
    }

    func testKillingAWindowWithAnotherLeftClosesItAndStaysAttached() {
        var tmux = server([
            .init(id: 0, index: 0, name: "window-0", panes: [0]),
            .init(id: 1, index: 1, name: "window-1", panes: [1])
        ])
        let answer = tmux.answer("kill-pane -t %1")

        XCTAssertTrue(answer.contains("%window-close @1\n"), answer)
        XCTAssertFalse(answer.contains("%exit"), answer)
        XCTAssertFalse(tmux.exited)
    }

    func testTheTransportClosesAfterTheExit() async throws {
        let transport = SimulatedTmuxControlTransport(server: server())
        let started = ContinuousClock.now
        let pieces = try await SimulatedTmuxTransportStartTests.output(
            of: transport, sending: "kill-session", limit: .seconds(5)
        ) { _ in false }

        let text = pieces.map(\.text).joined()
        XCTAssertTrue(text.hasSuffix("%exit\n"), text)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(4), "the stream ended at the exit, not at the limit")
    }
}
