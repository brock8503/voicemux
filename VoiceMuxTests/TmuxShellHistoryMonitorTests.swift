import XCTest

@testable import VoiceMux

/// The session follows each pane's `@voicemux-hist` with one subscription, and a change reaches the history cache
/// as a read of that pane.
@MainActor
final class TmuxShellHistoryMonitorTests: XCTestCase {
    func testItSubscribesOnceAttachedForEveryPaneWithThePaneInTheValue() async throws {
        var commands: [String] = []
        let monitor = TmuxShellHistoryMonitor(run: { commands.append($0); return "" })
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(commands, [], "not before the attach")

        monitor.isAttached = true
        try await waitUntil { commands.count == 1 }
        XCTAssertEqual(commands, ["refresh-client -B 'voicemux-hist:%*:#{pane_id} #{@voicemux-hist}'"])

        monitor.isAttached = false
        monitor.isAttached = true
        try await waitUntil { commands.count == 2 }
        XCTAssertEqual(commands.last, commands.first, "each attach subscribes again")
    }

    func testAChangeNamesItsPaneAndValue() async throws {
        var bumps: [String] = []
        let monitor = TmuxShellHistoryMonitor(run: { _ in "" })
        monitor.onBump = { pane, value in bumps.append("\(pane.rawValue)=\(value)") }
        monitor.subscriptionChanged(name: TmuxShellHistoryMonitor.subscriptionName, value: "%3 1-1")
        XCTAssertEqual(bumps, [], "nothing before it subscribes")

        monitor.isAttached = true
        monitor.subscriptionChanged(name: TmuxShellHistoryMonitor.subscriptionName, value: "%3 4242-7")
        monitor.subscriptionChanged(name: TmuxShellHistoryMonitor.subscriptionName, value: "%12 ")
        monitor.subscriptionChanged(name: TmuxPaneAppMonitor.subscriptionName, value: "%3 zsh")
        monitor.subscriptionChanged(name: TmuxShellHistoryMonitor.subscriptionName, value: "garbage")
        XCTAssertEqual(bumps, ["3=4242-7", "12="])
    }

    /// tmux 3.1 has no subscriptions: refused, it's logged as a refusal and the history keeps its timer.
    func testARefusalIsLoggedAndNotRetried() async throws {
        var commands = 0
        var refusals = 0
        let monitor = TmuxShellHistoryMonitor(
            run: { _ in
                commands += 1
                throw TmuxCommandError.commandFailed("unknown flag -B")
            },
            logRefusal: { _ in refusals += 1 }
        )
        monitor.isAttached = true
        try await waitUntil { refusals == 1 }
        monitor.subscriptionChanged(name: TmuxShellHistoryMonitor.subscriptionName, value: "%1 1-1")
        XCTAssertEqual(commands, 1)
    }

    /// Taking the subscription says the server can run the hook; refusing it (tmux before 3.2) says it can't. A
    /// connection lost on the way says nothing.
    func testTheSubscriptionsAnswerSaysWhetherTheHookCanRun() async throws {
        var support: [Bool] = []
        var refuses = false
        var fails = false
        let monitor = TmuxShellHistoryMonitor(
            run: { _ in
                if refuses { throw TmuxCommandError.commandFailed("unknown flag -B") }
                if fails { throw URLError(.networkConnectionLost) }
                return ""
            },
            logRefusal: { _ in },
            logFailure: { _ in }
        )
        monitor.onHookSupport = { support.append($0) }
        monitor.isAttached = true
        try await waitUntil { support == [true] }

        monitor.isAttached = false
        refuses = true
        monitor.isAttached = true
        try await waitUntil { support == [true, false] }

        monitor.isAttached = false
        refuses = false
        fails = true
        monitor.isAttached = true
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(support, [true, false])
    }

    /// The whole path: a subscription change the session reports reaches the cache, which reads the pane again.
    func testASubscriptionChangeReadsThatPanesHistoryAgain() async throws {
        var reads = 0
        var commands = ["ls"]
        let cache = ShellHistoryCache(
            paneCurrentCommand: { _ in "zsh" },
            read: { shell, limit in
                reads += 1
                return ShellHistory(shell: shell, entries: ShellHistory.recent(commands, limit: limit))
            }
        )
        let monitor = TmuxShellHistoryMonitor(run: { _ in "" })
        monitor.onBump = { pane, value in cache.historyBumped(pane, value: value) }
        monitor.isAttached = true
        cache.prefetch(5)
        try await waitUntil { cache.showsKey(for: 5) }

        commands.append("make test")
        monitor.subscriptionChanged(name: TmuxShellHistoryMonitor.subscriptionName, value: "%5 99-2")

        try await waitUntil { cache.state(for: 5) == .loaded(ShellHistory(shell: .zsh, entries: ["make test", "ls"])) }
        XCTAssertEqual(reads, 2)
        XCTAssertTrue(cache.hasHook(5))
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async throws {
        for _ in 0..<400 where !condition() {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(condition())
    }
}
