import XCTest

@testable import VoiceMux

/// The agent status Live Activity's lifecycle: when it starts, updates and ends, when it dims, and the stale date
/// that dims it once a backgrounded app is suspended.
@MainActor
final class AgentStatusActivityControllerTests: XCTestCase {
    private let one = UUID(), two = UUID()
    private var client = RecordingClient()
    private var clock = Date(timeIntervalSince1970: 1000)
    private var scheduled: [FakeScheduled] = []
    private var logged: [String] = []

    private func controller() async -> AgentStatusActivityController {
        let controller = AgentStatusActivityController(
            client: client,
            now: { [unowned self] in clock },
            schedule: { [unowned self] delay, action in
                let item = FakeScheduled(delay: delay, action: action)
                scheduled.append(item)
                return item
            },
            log: { [unowned self] in logged.append("\($0)") }
        )
        await controller.launched()
        client.calls.removeAll()
        return controller
    }

    private func session(
        _ id: UUID, _ states: [TerminalPaneAgentState], current: Bool = true
    ) -> AgentStatusSessionSnapshot {
        AgentStatusSessionSnapshot(id: id, states: states, isCurrent: current)
    }

    func testNoAgentsStartsNothing() async {
        let controller = await controller()
        controller.sessionsChanged([session(one, [])])
        await controller.settle()
        XCTAssertEqual(client.calls, [])
    }

    func testFirstAgentStartsWithCounts() async {
        let controller = await controller()
        controller.sessionsChanged([
            session(one, [.working, .working, .idle]), session(two, [.working, .needsAttention])
        ])
        await controller.settle()
        XCTAssertEqual(client.calls, ["start 3/1 current stale:nil"])
        XCTAssertEqual(logged, ["agentStatus.started"], "the UI test waits for this line")
    }

    func testAnIdleAgentAloneStartsWithZeroCounts() async {
        let controller = await controller()
        controller.sessionsChanged([session(one, [.idle])])
        await controller.settle()
        XCTAssertEqual(client.calls, ["start 0/0 current stale:nil"])
    }

    func testEqualCountsSendNoUpdate() async {
        let controller = await controller()
        controller.sessionsChanged([session(one, [.working, .needsAttention])])
        controller.sessionsChanged([session(one, [.needsAttention, .working])])
        controller.sessionsChanged([session(one, [.needsAttention, .working, .idle])])
        controller.sessionsChanged([session(one, [.working, .working])])
        await controller.settle()
        XCTAssertEqual(client.calls, ["start 1/1 current stale:nil", "update 2/0 current stale:nil"])
    }

    /// Review focus 5: one of two sessions drops; the island dims with the counts it had, and comes back bright
    /// with the first fresh read after the reconnect.
    func testOneSessionDroppingDimsUntilFreshRead() async {
        let controller = await controller()
        controller.sessionsChanged([session(one, [.working]), session(two, [.needsAttention])])
        controller.sessionsChanged([session(one, [.working]), session(two, [], current: false)])
        controller.sessionsChanged([session(one, [.working, .working]), session(two, [], current: false)])
        controller.sessionsChanged([session(one, [.working, .working]), session(two, [.working])])
        await controller.settle()
        XCTAssertEqual(client.calls, [
            "start 1/1 current stale:nil",
            "update 1/1 dimmed stale:nil",
            "update 2/1 dimmed stale:nil",
            "update 3/0 current stale:nil"
        ])
    }

    func testZeroCountsKeepActivity() async {
        let controller = await controller()
        controller.sessionsChanged([session(one, [.working])])
        controller.sessionsChanged([session(one, [.idle])])
        controller.sessionsChanged([session(one, [])])
        await controller.settle()
        XCTAssertEqual(client.calls, ["start 1/0 current stale:nil", "update 0/0 current stale:nil"])
    }

    func testLastSessionClosedEnds() async {
        let controller = await controller()
        controller.sessionsChanged([session(one, [.working]), session(two, [.working])])
        controller.sessionsChanged([session(one, [.working])])
        controller.sessionsChanged([])
        await controller.settle()
        XCTAssertEqual(client.calls, ["start 2/0 current stale:nil", "update 1/0 current stale:nil", "end"])

        controller.sessionsChanged([session(one, [.needsAttention])])
        await controller.settle()
        XCTAssertEqual(client.calls.last, "start 0/1 current stale:nil", "the next attach starts a new one")
    }

    func testBackgroundSetsStaleDateAndRefreshesBeforeIt() async throws {
        let controller = await controller()
        controller.sessionsChanged([session(one, [.working])])
        controller.appDidEnterBackground(remaining: 300)
        await controller.settle()
        XCTAssertEqual(client.calls, ["start 1/0 current stale:nil", "update 1/0 current stale:1300"])
        XCTAssertEqual(scheduled.map(\.delay), [270])

        clock += 270
        try XCTUnwrap(scheduled.last).action()
        await controller.settle()
        XCTAssertEqual(client.calls.last, "update 1/0 current stale:1570", "equal counts, but the date moves on")
        XCTAssertEqual(scheduled.map(\.delay), [270, 270])
    }

    /// Once the counts can't be kept current, the date isn't moved on: it lapses and iOS dims what's shown.
    func testBackgroundRefreshStopsWhenNotCurrent() async throws {
        let controller = await controller()
        controller.sessionsChanged([session(one, [.working])])
        controller.appDidEnterBackground(remaining: 300)
        controller.sessionsChanged([session(one, [], current: false)])
        clock += 270
        try XCTUnwrap(scheduled.last).action()
        await controller.settle()
        XCTAssertEqual(client.calls.last, "update 1/0 dimmed stale:1300")
    }

    /// A short background window gets no refresh, rather than one due at once.
    func testShortBackgroundWindowSchedulesNoRefresh() async {
        let controller = await controller()
        controller.sessionsChanged([session(one, [.working])])
        controller.appDidEnterBackground(remaining: 25)
        await controller.settle()
        XCTAssertEqual(client.calls.last, "update 1/0 current stale:1025")
        XCTAssertEqual(scheduled.count, 0)
    }

    func testForegroundClearsStaleDate() async {
        let controller = await controller()
        controller.sessionsChanged([session(one, [.working])])
        controller.appDidEnterBackground(remaining: 300)
        controller.appWillEnterForeground()
        await controller.settle()
        XCTAssertEqual(client.calls.last, "update 1/0 current stale:nil")
        XCTAssertTrue(scheduled.allSatisfy(\.isCancelled))
    }

    /// Review focus 2: Live Activities switched off, or a start that throws. Nothing is retried for every change,
    /// and one log line says why.
    func testDisabledActivitiesStartNothingAndLogOnce() async {
        client.enabled = false
        let controller = await controller()
        controller.sessionsChanged([session(one, [.working])])
        controller.sessionsChanged([session(one, [.needsAttention])])
        await controller.settle()
        XCTAssertEqual(client.calls, [])
        XCTAssertEqual(logged, ["agentStatus.activitiesDisabled"])

        client.enabled = true
        client.startError = URLError(.unknown)
        controller.sessionsChanged([session(one, [.working])])
        controller.sessionsChanged([session(one, [.working, .working])])
        await controller.settle()
        XCTAssertEqual(client.starts, 1, "a failed start isn't retried on every change")
        XCTAssertEqual(logged, ["agentStatus.activitiesDisabled", "agentStatus.startFailed"])
    }

    /// Review focus 3: a launch after a background kill ends the leftover activity before starting one.
    func testLaunchEndsLeftoverActivitiesBeforeStarting() async {
        let controller = AgentStatusActivityController(client: client, log: { _ in })
        controller.sessionsChanged([session(one, [.working])])
        await controller.settle()
        XCTAssertEqual(client.calls, [], "nothing starts before the leftovers end")

        await controller.launched()
        await controller.settle()
        XCTAssertEqual(client.calls, ["endAll", "start 1/0 current stale:nil"])
    }

    func testTerminateEnds() async {
        let controller = await controller()
        controller.sessionsChanged([session(one, [.working])])
        controller.appWillTerminate()
        await controller.settle()
        XCTAssertEqual(client.calls, ["start 1/0 current stale:nil", "end"])
    }
}

@MainActor
private final class RecordingClient: AgentStatusActivityClient {
    var enabled = true
    var startError: (any Error)?
    var calls: [String] = []
    var starts = 0

    var areActivitiesEnabled: Bool { enabled }

    func endAll() async { calls.append("endAll") }

    func start(_ state: AgentStatusAttributes.ContentState, staleDate: Date?) throws {
        starts += 1
        if let startError { throw startError }
        calls.append("start " + Self.describe(state, staleDate))
    }

    func update(_ state: AgentStatusAttributes.ContentState, staleDate: Date?) async {
        calls.append("update " + Self.describe(state, staleDate))
    }

    func end() async { calls.append("end") }

    private static func describe(_ state: AgentStatusAttributes.ContentState, _ staleDate: Date?) -> String {
        let stale = staleDate.map { "\(Int($0.timeIntervalSince1970))" } ?? "nil"
        let shown = state.isCurrent ? "current" : "dimmed"
        return "\(state.counts.working)/\(state.counts.waiting) \(shown) stale:\(stale)"
    }
}

@MainActor
private final class FakeScheduled: AgentStatusScheduled {
    let delay: TimeInterval
    let action: @MainActor () -> Void
    private(set) var isCancelled = false

    init(delay: TimeInterval, action: @escaping @MainActor () -> Void) {
        self.delay = delay
        self.action = action
    }

    func cancel() { isCancelled = true }
}
