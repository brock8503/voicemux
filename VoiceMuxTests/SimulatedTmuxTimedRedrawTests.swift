import XCTest
@testable import VoiceMux

/// When the simulated transport sends the redraws `VOICEMUX_UI_TEST_TMUX_REDRAW` times from the attach, and the
/// frames of those that repeat.
final class SimulatedTmuxTimedRedrawTests: XCTestCase {
    private static let oneWindow = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#

    private func server(redraw: String, lines: String? = nil) throws -> SimulatedTmuxServer {
        var environment = ["VOICEMUX_UI_TEST_TMUX_WINDOWS": Self.oneWindow, "VOICEMUX_UI_TEST_TMUX_REDRAW": redraw]
        environment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = lines
        return try XCTUnwrap(SimulatedTmuxServer(environment: environment))
    }

    /// The transport's output from its start, each piece with how long after the start it came, until `done` holds
    /// for all of it or `limit` passes.
    private func output(
        of tmux: SimulatedTmuxServer, limit: Duration = .seconds(6), until done: @escaping (String) -> Bool
    ) async throws -> [(at: Duration, text: String)] {
        let transport = SimulatedTmuxControlTransport(server: tmux)
        let started = ContinuousClock.now
        try await transport.start(initialViewport: nil)
        let timeout = Task {
            try await Task.sleep(for: limit)
            await transport.close(disposition: .invalidated)
        }
        defer { timeout.cancel() }
        var pieces: [(at: Duration, text: String)] = []
        for try await data in transport.receivedBytes {
            pieces.append((ContinuousClock.now - started, String(bytes: data, encoding: .utf8) ?? ""))
            if done(pieces.map(\.text).joined()) { break }
        }
        return pieces
    }

    private func firstPiece(
        containing text: String, in pieces: [(at: Duration, text: String)], file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> (at: Duration, text: String) {
        try XCTUnwrap(pieces.first { $0.text.contains(text) }, "never sent", file: file, line: line)
    }

    func testTheBusyPaneEntersItsAlternateScreenAtItsTime() async throws {
        let tmux = try server(redraw: "alternate_after=1")
        var expected = tmux
        let enter = expected.enterAlternateScreen()
        let pieces = try await output(of: tmux) { $0.contains(enter) }
        XCTAssertGreaterThanOrEqual(try firstPiece(containing: enter, in: pieces).at, .seconds(1))
    }

    func testTheBusyPaneLeavesItsAlternateScreenAtItsTime() async throws {
        let tmux = try server(redraw: "alternate_after=1,alternate_exit_after=2")
        var expected = tmux
        _ = expected.enterAlternateScreen()
        let leave = expected.leaveAlternateScreen()
        XCTAssertFalse(leave.isEmpty)
        let pieces = try await output(of: tmux) { $0.contains(leave) }
        XCTAssertGreaterThanOrEqual(try firstPiece(containing: leave, in: pieces).at, .seconds(2))
    }

    func testLeavingAnAlternateScreenNeverEnteredSendsNothing() async throws {
        let tmux = try server(redraw: "alternate_exit_after=1")
        let pieces = try await output(of: tmux, limit: .seconds(2)) { _ in false }
        XCTAssertEqual(pieces.map(\.text), [tmux.greeting])
    }

    func testAWideSecondClientAttachesAtItsTime() async throws {
        let tmux = try server(redraw: "wide_client_after=1")
        var expected = tmux
        let attach = expected.attachWideClient()
        XCTAssertFalse(attach.isEmpty)
        let pieces = try await output(of: tmux) { $0.contains(attach) }
        XCTAssertGreaterThanOrEqual(try firstPiece(containing: attach, in: pieces).at, .seconds(1))
    }

    func testTheBusyPaneClearsAndReprintsAtItsTime() async throws {
        let tmux = try server(redraw: "clear_3j_after=1", lines: "3")
        let reprint = tmux.reprint(of: [tmux.busyPane]).map(\.1).filter { !$0.isEmpty }
        let first = try XCTUnwrap(reprint.first)
        let pieces = try await output(of: tmux) { $0.contains(first) }
        XCTAssertGreaterThanOrEqual(try firstPiece(containing: first, in: pieces).at, .seconds(1))
    }

    func testTheSpinnerDrawsItsFramesInTurnOnceThePanesPrint() async throws {
        let tmux = try server(redraw: "spinner_fps=10", lines: "3")
        let frames = (0..<3).map { tmux.spinnerFrame($0) }
        let pieces = try await output(of: tmux) { $0.contains(frames[2]) }
        let sent = pieces.map(\.text).filter { frames.contains($0) }
        XCTAssertEqual(Array(sent.prefix(3)), frames)
        XCTAssertGreaterThanOrEqual(try firstPiece(containing: frames[0], in: pieces).at, .seconds(2))
    }

    func testWithoutTimedRedrawsOnlyTheGreetingComes() async throws {
        let tmux = try server(redraw: "")
        let pieces = try await output(of: tmux, limit: .seconds(2)) { _ in false }
        XCTAssertEqual(pieces.map(\.text), [tmux.greeting])
    }
}
