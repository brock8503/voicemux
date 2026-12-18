import XCTest

@testable import VoiceMux

/// tmux tells a control client nothing when a pane's program exits under `remain-on-exit on`: it draws its
/// "Pane is dead" line into the pane's screen, which no `%output` carries. The monitor follows each pane's
/// `pane_dead` with one subscription and asks for the pane's screen again when it changes, so the app shows what tmux
/// shows: the line when the pane dies, and the fresh screen when `respawn-pane` brings it back.
@MainActor
final class TmuxPaneDeadMonitorTests: XCTestCase {
    private func dead(_ value: String, _ monitor: TmuxPaneDeadMonitor) {
        monitor.subscriptionChanged(name: TmuxPaneDeadMonitor.subscriptionName, value: value)
    }

    func testItSubscribesOnceAttachedForEveryPaneWithThePaneInTheValue() async throws {
        var commands: [String] = []
        let monitor = TmuxPaneDeadMonitor(run: { commands.append($0); return "" })
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(commands, [], "not before the attach")

        monitor.isAttached = true
        try await waitUntil { commands.count == 1 }
        XCTAssertEqual(commands, ["refresh-client -B 'voicemux-dead:%*:#{pane_id} #{pane_dead}'"])

        monitor.isAttached = false
        monitor.isAttached = true
        try await waitUntil { commands.count == 2 }
        XCTAssertEqual(commands.last, commands.first, "each attach subscribes again")
    }

    func testAPaneThatDiesAndComesBackIsReadAgainEachTime() {
        var recaptured: [UInt64] = []
        let monitor = TmuxPaneDeadMonitor(run: { _ in "" })
        monitor.onRecapture = { recaptured.append($0.rawValue) }
        monitor.isAttached = true

        dead("%3 0", monitor)
        dead("%4 1", monitor)
        XCTAssertEqual(recaptured, [], "the attach's capture already has each pane's screen")

        dead("%3 1", monitor)
        dead("%3 1", monitor)
        XCTAssertEqual(recaptured, [3], "once when it dies")

        dead("%3 0", monitor)
        dead("%4 0", monitor)
        XCTAssertEqual(recaptured, [3, 3, 4], "again when respawned")
    }

    func testOtherValuesAndADetachedMonitorChangeNothing() {
        var recaptured: [UInt64] = []
        let monitor = TmuxPaneDeadMonitor(run: { _ in "" })
        monitor.onRecapture = { recaptured.append($0.rawValue) }
        dead("%3 0", monitor)
        dead("%3 1", monitor)
        XCTAssertEqual(recaptured, [], "nothing before it subscribes")

        monitor.isAttached = true
        dead("%5 0", monitor)
        monitor.subscriptionChanged(name: TmuxAgentStateMonitor.subscriptionName, value: "%5 1")
        dead("garbage", monitor)
        dead("%5 2", monitor)
        XCTAssertEqual(recaptured, [])

        // A detach forgets what it knew: the next attach captures every pane again.
        monitor.isAttached = false
        monitor.isAttached = true
        dead("%5 1", monitor)
        XCTAssertEqual(recaptured, [])
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition())
    }
}
