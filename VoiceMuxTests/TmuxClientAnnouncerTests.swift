import XCTest

@testable import VoiceMux

/// Each attach tells the server which VoiceMux build is attached: the global environment holds the latest, and a
/// server option per client holds each client's. A clean stop takes its own option away.
@MainActor
final class TmuxClientAnnouncerTests: XCTestCase {
    private let build = TmuxClientAnnouncer.Build(
        version: "1.4", build: "486862", deviceModel: "iPhone17,1", systemVersion: "26.1"
    )
    private let connectedAt = Date(timeIntervalSince1970: 1_796_000_000)

    func testAClientsNameBecomesAnOptionKey() {
        XCTAssertEqual(TmuxClientAnnouncer.optionName(forClient: "/dev/pts/3"), "@voicemux-client-dev-pts-3")
        XCTAssertEqual(TmuxClientAnnouncer.optionName(forClient: "client-4242"), "@voicemux-client-client-4242")
        XCTAssertEqual(TmuxClientAnnouncer.optionName(forClient: "/dev/ttys003"), "@voicemux-client-dev-ttys003")
        XCTAssertEqual(TmuxClientAnnouncer.optionName(forClient: "a b'c;d\u{e9}"), "@voicemux-client-a-b-c-d-")
        XCTAssertNil(TmuxClientAnnouncer.optionName(forClient: "///"))
        XCTAssertNil(TmuxClientAnnouncer.optionName(forClient: ""))
    }

    func testTheCommandsCarryTheVersionBuildDeviceAndSystemOnly() {
        let commands = TmuxClientAnnouncer.announceCommands(client: "/dev/pts/3", build: build, connectedAt: connectedAt)
        XCTAssertEqual(commands, [
            "set-environment -g VOICEMUX_APP_VERSION '1.4 (486862)'",
            "set-option -s @voicemux-client-dev-pts-3 '1.4 (486862) iPhone17,1 iOS 26.1 2026-11-30T00:53:20Z'",
        ])
        XCTAssertEqual(TmuxClientAnnouncer.unsetCommand(option: "@voicemux-client-dev-pts-3"),
                       "set-option -su @voicemux-client-dev-pts-3")
    }

    /// A quote can't end the tmux word early: anything outside a short safe set becomes `_`.
    func testAnOddVersionCantBreakTheQuoting() {
        let odd = TmuxClientAnnouncer.Build(version: "1'; kill-server; '", build: "1", deviceModel: "x", systemVersion: "1")
        let commands = TmuxClientAnnouncer.announceCommands(client: "c", build: odd, connectedAt: connectedAt)
        XCTAssertEqual(commands[0], "set-environment -g VOICEMUX_APP_VERSION '1__ kill-server_ _ (1)'")
        XCTAssertEqual(commands[0].filter { $0 == "'" }.count, 2)
        XCTAssertEqual(commands[1].filter { $0 == "'" }.count, 2)
    }

    /// Two phones on one server: each has its own entry, the environment holds the one that attached last, and one
    /// leaving takes only its own entry away. Neither touches the options the config monitor reads.
    func testTwoClientsEachAnnounceAndLeaveOnlyTheirOwn() async throws {
        let store = SimulatedTmuxServerStore()
        let phone = Client(name: "/dev/pts/1", store: store)
        let tablet = Client(name: "/dev/pts/2", store: store)
        let globalOptions = phone.output("show-options -g")
        let older = TmuxClientAnnouncer.Build(version: "1.3", build: "486555", deviceModel: "iPad16,3", systemVersion: "18.6")

        let first = TmuxClientAnnouncer(build: build, run: phone.run, now: { self.connectedAt })
        let second = TmuxClientAnnouncer(build: older, run: tablet.run, now: { self.connectedAt })
        first.isAttached = true
        try await waitUntil { store.allServerOptions.count == 1 }
        second.isAttached = true
        try await waitUntil { store.allServerOptions.count == 2 }

        XCTAssertEqual(store.environment("VOICEMUX_APP_VERSION"), "1.3 (486555)", "the latest to attach")
        XCTAssertEqual(store.allServerOptions["@voicemux-client-dev-pts-1"],
                       "1.4 (486862) iPhone17,1 iOS 26.1 2026-11-30T00:53:20Z")
        XCTAssertEqual(store.allServerOptions["@voicemux-client-dev-pts-2"],
                       "1.3 (486555) iPad16,3 iOS 18.6 2026-11-30T00:53:20Z")
        XCTAssertEqual(phone.output("show-environment -g VOICEMUX_APP_VERSION"), "VOICEMUX_APP_VERSION=1.3 (486555)\n")
        XCTAssertEqual(phone.output("show-options -g"), globalOptions, "the config monitor's options changed")
        XCTAssertFalse((phone.commands + tablet.commands).contains { $0.contains("voicemux-rev") })

        await second.leave()
        XCTAssertEqual(Array(store.allServerOptions.keys), ["@voicemux-client-dev-pts-1"])
        XCTAssertEqual(tablet.commands.last, "set-option -su @voicemux-client-dev-pts-2")
    }

    /// A reconnect announces again; a leave before anything was announced sends nothing.
    func testEachAttachAnnouncesAgain() async throws {
        let store = SimulatedTmuxServerStore()
        let phone = Client(name: "/dev/pts/1", store: store)
        let announcer = TmuxClientAnnouncer(build: build, run: phone.run, now: { self.connectedAt })
        await announcer.leave()
        XCTAssertEqual(phone.commands, [])

        announcer.isAttached = true
        try await waitUntil { phone.commands.count == 3 }
        announcer.isAttached = false
        announcer.isAttached = true
        try await waitUntil { phone.commands.count == 6 }
        XCTAssertEqual(Array(phone.commands[3...]), Array(phone.commands[..<3]))
        XCTAssertEqual(phone.commands[0], TmuxClientAnnouncer.clientNameCommand)
    }

    /// A stop that comes once tmux has taken the client's entry, before its answer is back, still takes it away.
    func testALeaveBeforeTheEntrysAnswerIsBackStillTakesItAway() async throws {
        let store = SimulatedTmuxServerStore()
        let phone = Client(name: "/dev/pts/1", store: store)
        var answer: CheckedContinuation<Void, Never>?
        let announcer = TmuxClientAnnouncer(build: build, run: { command in
            let output = try await phone.run(command)
            if command.hasPrefix("set-option -s ") {
                await withCheckedContinuation { answer = $0 }
            }
            return output
        }, now: { self.connectedAt })
        announcer.isAttached = true
        try await waitUntil { answer != nil }
        XCTAssertEqual(store.allServerOptions.count, 1)

        await announcer.leave()
        answer?.resume()
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertTrue(store.allServerOptions.isEmpty, "the entry stayed after the stop")
    }

    /// A link that's going may never answer: the stop waits a moment at most.
    func testALeaveTmuxNeverAnswersEndsAtItsLimit() async throws {
        var hangs = false
        let store = SimulatedTmuxServerStore()
        let phone = Client(name: "/dev/pts/1", store: store)
        let announcer = TmuxClientAnnouncer(build: build, run: { command in
            if hangs { try await Task.sleep(for: .seconds(30)) }
            return try await phone.run(command)
        }, now: { self.connectedAt })
        announcer.isAttached = true
        try await waitUntil { store.allServerOptions.count == 1 }

        hangs = true
        let started = ContinuousClock.now
        await announcer.leave(limit: .milliseconds(100))
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(2))
    }

    /// A link already down (the session no longer attached) can't take the unset: the stop sends nothing and
    /// doesn't wait, and the plugin's reader prunes the entry.
    func testALeaveOnALinkAlreadyDownSendsNothingAndDoesntWait() async throws {
        var hangs = false
        let store = SimulatedTmuxServerStore()
        let phone = Client(name: "/dev/pts/1", store: store)
        let announcer = TmuxClientAnnouncer(build: build, run: { command in
            if hangs { try await Task.sleep(for: .seconds(30)) }
            return try await phone.run(command)
        }, now: { self.connectedAt })
        announcer.isAttached = true
        try await waitUntil { store.allServerOptions.count == 1 }
        let sent = phone.commands.count

        hangs = true
        announcer.isAttached = false
        let started = ContinuousClock.now
        await announcer.leave(limit: .seconds(1))

        XCTAssertLessThan(ContinuousClock.now - started, .milliseconds(500), "the stop waited on a link that's down")
        XCTAssertEqual(phone.commands.count, sent, "an unset went to a link that's down")
    }

    /// Once tmux answers, the leave's timeout is cancelled rather than left to run out.
    func testALeaveTmuxAnswersCancelsItsTimeout() async throws {
        let store = SimulatedTmuxServerStore()
        let phone = Client(name: "/dev/pts/1", store: store)
        let timeouts = TimeoutRecorder()
        let announcer = TmuxClientAnnouncer(
            build: build,
            run: phone.run,
            now: { self.connectedAt },
            sleep: { duration in
                do {
                    try await Task.sleep(for: duration)
                } catch {
                    await timeouts.noteCancelled()
                    throw error
                }
            }
        )
        announcer.isAttached = true
        try await waitUntil { store.allServerOptions.count == 1 }

        await announcer.leave(limit: .seconds(30))

        XCTAssertTrue(store.allServerOptions.isEmpty)
        for _ in 0..<400 where !(await timeouts.cancelled) {
            try await Task.sleep(for: .milliseconds(5))
        }
        let cancelled = await timeouts.cancelled
        XCTAssertTrue(cancelled, "the leave's timeout ran on after tmux answered")
    }

    private actor TimeoutRecorder {
        private(set) var cancelled = false
        func noteCancelled() { cancelled = true }
    }

    /// One simulated control client: its commands go to a simulated server that shares `store` with the others.
    @MainActor private final class Client {
        private var server: SimulatedTmuxServer
        private(set) var commands: [String] = []

        init(name: String, store: SimulatedTmuxServerStore) {
            server = SimulatedTmuxServer(windows: [.init(id: 0, index: 0, name: "window-0", panes: [0])])
            server.clientName = name
            server.store = store
        }

        var run: @MainActor (String) async throws -> String {
            { [unowned self] command in
                self.commands.append(command)
                return self.output(command)
            }
        }

        /// The reply's body, without its `%begin` and `%end` lines.
        func output(_ command: String) -> String {
            let lines = server.answer(command).split(separator: "\n", omittingEmptySubsequences: false)
            return lines.dropFirst().dropLast(2).map { $0 + "\n" }.joined()
        }
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async throws {
        for _ in 0..<400 where !condition() {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(condition())
    }
}
