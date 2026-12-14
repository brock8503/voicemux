import XCTest

@testable import VoiceMux

/// The session follows each pane's `@agent_active` with one subscription, so an agent's state reaches the
/// navigation menu and the island as soon as it changes, without waiting for a topology change.
@MainActor
final class TmuxAgentStateMonitorTests: XCTestCase {
    func testItSubscribesOnceAttachedForEveryPaneWithThePaneInTheValue() async throws {
        var commands: [String] = []
        let monitor = TmuxAgentStateMonitor(run: { commands.append($0); return "" })
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(commands, [], "not before the attach")

        monitor.isAttached = true
        try await waitUntil { commands.count == 1 }
        XCTAssertEqual(commands, ["refresh-client -B 'voicemux-agent:%*:#{pane_id} #{@agent_active}'"])

        monitor.isAttached = false
        monitor.isAttached = true
        try await waitUntil { commands.count == 2 }
        XCTAssertEqual(commands.last, commands.first, "each attach subscribes again")
    }

    /// A reconnect attaches again: the subscription went with the old attach, so the monitor asks tmux for it once
    /// more, and a value tmux reports after that still reaches the pane.
    func testAReattachResubscribesAndItsValuesStillUpdateThePane() async throws {
        let adapter = TmuxTerminalScreenAdapter()
        adapter.paneTitlesQuery = { _ in "%1 1 0\t1\tclaude\tone\n" }
        adapter.refreshPaneTitles()
        try await waitUntil { adapter.paneAgentStates.count == 1 }
        var commands: [String] = []
        let monitor = TmuxAgentStateMonitor(run: { commands.append($0); return "" })
        monitor.onChange = { pane, state in adapter.applyAgentState(state, to: pane) }

        monitor.isAttached = true
        try await waitUntil { commands.count == 1 }
        monitor.isAttached = false
        monitor.subscriptionChanged(name: TmuxAgentStateMonitor.subscriptionName, value: "%1 0")
        XCTAssertEqual(adapter.paneAgentStates[TmuxPaneID(rawValue: 1)], .working, "nothing while detached")

        monitor.isAttached = true
        try await waitUntil { commands.count == 2 }
        XCTAssertEqual(commands, [TmuxAgentStateMonitor.subscribeCommand, TmuxAgentStateMonitor.subscribeCommand])

        monitor.subscriptionChanged(name: TmuxAgentStateMonitor.subscriptionName, value: "%1 2")
        XCTAssertEqual(adapter.paneAgentStates[TmuxPaneID(rawValue: 1)], .needsAttention)
    }

    func testAChangeNamesItsPaneAndState() async throws {
        var changes: [String] = []
        let monitor = TmuxAgentStateMonitor(run: { _ in "" })
        monitor.onChange = { pane, state in changes.append("\(pane.rawValue)=\(state.map { "\($0)" } ?? "none")") }
        monitor.subscriptionChanged(name: TmuxAgentStateMonitor.subscriptionName, value: "%3 1")
        XCTAssertEqual(changes, [], "nothing before it subscribes")

        monitor.isAttached = true
        monitor.subscriptionChanged(name: TmuxAgentStateMonitor.subscriptionName, value: "%3 2")
        monitor.subscriptionChanged(name: TmuxAgentStateMonitor.subscriptionName, value: "%12 ")
        monitor.subscriptionChanged(name: TmuxShellHistoryMonitor.subscriptionName, value: "%3 1")
        monitor.subscriptionChanged(name: TmuxAgentStateMonitor.subscriptionName, value: "garbage")
        XCTAssertEqual(changes, ["3=needsAttention", "12=none"])
    }

    /// Review focus 1: an agent in a session that isn't on screen changes state with no layout change, and the
    /// adapter has it at once.
    func testAgentStateChangeWithoutTopologyChangeUpdatesStates() async throws {
        let adapter = TmuxTerminalScreenAdapter()
        adapter.paneTitlesQuery = { _ in "%1 1 0\t1\tclaude\tone\n%2 1 1\t1\tclaude\ttwo\n" }
        adapter.refreshPaneTitles()
        try await waitUntil { adapter.paneAgentStates.count == 2 }
        let monitor = TmuxAgentStateMonitor(run: { _ in "" })
        monitor.onChange = { pane, state in adapter.applyAgentState(state, to: pane) }
        monitor.isAttached = true

        monitor.subscriptionChanged(name: TmuxAgentStateMonitor.subscriptionName, value: "%2 2")

        XCTAssertEqual(adapter.paneAgentStates[TmuxPaneID(rawValue: 2)], .needsAttention)
        XCTAssertEqual(adapter.paneAgentStates[TmuxPaneID(rawValue: 1)], .working)

        // The agent ended: tmux expands the unset option to nothing, and the pane stops counting.
        monitor.subscriptionChanged(name: TmuxAgentStateMonitor.subscriptionName, value: "%2 ")
        XCTAssertEqual(adapter.paneAgentStates, [TmuxPaneID(rawValue: 1): .working])
    }

    func testUnsetAgentRemovesPane() async throws {
        let adapter = TmuxTerminalScreenAdapter()
        adapter.paneTitlesQuery = { _ in "%1 1 0\t1\tclaude\tone\n%2 1 1\t2\tclaude\ttwo\n" }
        adapter.refreshPaneTitles()
        try await waitUntil { adapter.paneAgentStates.count == 2 }

        adapter.applyAgentState(nil, to: TmuxPaneID(rawValue: 2))

        XCTAssertEqual(adapter.paneAgentStates, [TmuxPaneID(rawValue: 1): .working])
    }

    /// A state the adapter already has sends no change, so the menu doesn't redraw for a repeated report.
    func testARepeatedStateSendsNothing() async throws {
        let adapter = TmuxTerminalScreenAdapter()
        adapter.paneTitlesQuery = { _ in "%1 1 0\t1\tclaude\tone\n" }
        adapter.refreshPaneTitles()
        try await waitUntil { adapter.paneAgentStates.count == 1 }
        var sends = 0
        let observation = adapter.objectWillChange.sink { sends += 1 }

        adapter.applyAgentState(.working, to: TmuxPaneID(rawValue: 1))
        XCTAssertEqual(sends, 0)
        adapter.applyAgentState(.idle, to: TmuxPaneID(rawValue: 1))
        XCTAssertEqual(sends, 1, "a change rides the property's own send")
        observation.cancel()
    }

    /// Review focus 4: tmux 3.1 refuses `refresh-client -B`. One info line, no retry, and the titles reads still
    /// fill the states.
    func testRefusedSubscriptionFallsBackQuietly() async throws {
        var commands = 0
        var refusals = 0
        var failures = 0
        let monitor = TmuxAgentStateMonitor(
            run: { _ in
                commands += 1
                throw TmuxCommandError.commandFailed("unknown flag -B")
            },
            logRefusal: { _ in refusals += 1 },
            logFailure: { _ in failures += 1 }
        )
        var changes = 0
        monitor.onChange = { _, _ in changes += 1 }
        monitor.isAttached = true
        try await waitUntil { refusals == 1 }
        monitor.subscriptionChanged(name: TmuxAgentStateMonitor.subscriptionName, value: "%1 1")
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(commands, 1, "refused once, never asked again")
        XCTAssertEqual(failures, 0)
        XCTAssertEqual(changes, 0)

        let adapter = TmuxTerminalScreenAdapter()
        adapter.paneTitlesQuery = { _ in "%1 1 0\t2\tclaude\tone\n" }
        adapter.refreshPaneTitles()
        try await waitUntil { adapter.paneAgentStates[TmuxPaneID(rawValue: 1)] == .needsAttention }
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async throws {
        for _ in 0..<400 where !condition() {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(condition())
    }
}
