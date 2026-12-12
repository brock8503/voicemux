import XCTest
@testable import VoiceMux

/// What the simulated transport sends from its first attach on: the greeting at once, then what its server is set
/// to do later. Only first connections: a server set to drop or abort counts its connections across the process, so
/// a test of it would make a later test's attach a reconnect.
final class SimulatedTmuxTransportStartTests: XCTestCase {
    private static let oneWindow = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#

    private func server(_ environment: [String: String] = [:]) throws -> SimulatedTmuxServer {
        try XCTUnwrap(SimulatedTmuxServer(environment: ["VOICEMUX_UI_TEST_TMUX_WINDOWS": Self.oneWindow]
            .merging(environment) { $1 }))
    }

    /// The transport's output from its start, each piece with how long after the start it came, until `done` holds
    /// for all of it or `limit` passes. `command`, if any, is sent once the transport has started.
    private static func output(
        of transport: SimulatedTmuxControlTransport, sending command: String? = nil, limit: Duration = .seconds(8),
        until done: @escaping (String) -> Bool
    ) async throws -> [(at: Duration, text: String)] {
        let started = ContinuousClock.now
        try await transport.start(initialViewport: nil)
        if let command { try await transport.send(Data((command + "\n").utf8)) }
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

    func testTheGreetingComesFirstAndAtOnce() async throws {
        let tmux = try server()
        let pieces = try await Self.output(of: SimulatedTmuxControlTransport(server: tmux)) { !$0.isEmpty }
        XCTAssertEqual(pieces.first?.text, tmux.greeting)
        XCTAssertLessThan(try XCTUnwrap(pieces.first).at, .seconds(1))
    }

    func testThePanesPrintTheirLinesTwoSecondsAfterTheGreeting() async throws {
        let tmux = try server(["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES": "3"])
        let lines = tmux.scrollbackOutput
        XCTAssertFalse(lines.isEmpty)
        let pieces = try await Self.output(of: SimulatedTmuxControlTransport(server: tmux)) { $0.contains(lines) }
        let text = pieces.map(\.text).joined()
        XCTAssertTrue(text.hasPrefix(tmux.greeting + lines), "the panes' lines come next, whole")
        let printed = try XCTUnwrap(pieces.first { $0.text.contains("%output %0 ") })
        XCTAssertGreaterThanOrEqual(printed.at, .seconds(2))
    }

    func testWithoutLinesNothingFollowsTheGreeting() async throws {
        let tmux = try server()
        XCTAssertTrue(tmux.scrollbackOutput.isEmpty)
        let transport = SimulatedTmuxControlTransport(server: tmux)
        let pieces = try await Self.output(of: transport, limit: .seconds(3)) { _ in false }
        XCTAssertEqual(pieces.map(\.text), [tmux.greeting])
    }

    func testASessionMadeLaterIsToldAfterItsDelay() async throws {
        let name = "start-tests-late"
        defer { SimulatedSessionChanges.shared.kill(name) }
        let tmux = try server([
            "VOICEMUX_UI_TEST_TMUX_LATE_SESSION": name, "VOICEMUX_UI_TEST_TMUX_LATE_SESSION_AFTER": "0.5"
        ])
        let told = "%unlinked-window-add @900\n%sessions-changed\n"
        let pieces = try await Self.output(of: SimulatedTmuxControlTransport(server: tmux)) { $0.contains(told) }
        let piece = try XCTUnwrap(pieces.first { $0.text.contains(told) })
        XCTAssertGreaterThanOrEqual(piece.at, .milliseconds(500))
        XCTAssertTrue(SimulatedSessionChanges.shared.applied(to: []).contains(name))
    }

    func testAConnectionClosedFirstIsToldOfNoLaterSession() async throws {
        let name = "start-tests-closed"
        defer { SimulatedSessionChanges.shared.kill(name) }
        let tmux = try server([
            "VOICEMUX_UI_TEST_TMUX_LATE_SESSION": name, "VOICEMUX_UI_TEST_TMUX_LATE_SESSION_AFTER": "0.5"
        ])
        let transport = SimulatedTmuxControlTransport(server: tmux)
        let pieces = try await Self.output(of: transport, limit: .milliseconds(100)) { _ in false }
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(pieces.map(\.text), [tmux.greeting])
        XCTAssertFalse(SimulatedSessionChanges.shared.applied(to: []).contains(name))
    }

    func testALateClientSizeIsTakenAfterItsDelay() async throws {
        let tmux = try server(["VOICEMUX_UI_TEST_TMUX_LATE_CLIENT_SIZE": "0.5"])
        let transport = SimulatedTmuxControlTransport(server: tmux)
        let pieces = try await Self.output(of: transport, sending: "refresh-client -C 50x33") {
            $0.contains("%layout-change")
        }
        let resized = try XCTUnwrap(pieces.first { $0.text.contains("%layout-change @0") })
        XCTAssertGreaterThanOrEqual(resized.at, .milliseconds(500))
        XCTAssertTrue(resized.text.contains("50x33"), resized.text)
    }
}
