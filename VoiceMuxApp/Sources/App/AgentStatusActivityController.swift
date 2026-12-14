import Foundation

/// One attached session as the agent status sees it: its panes' agent states, and whether they are current.
struct AgentStatusSessionSnapshot: Equatable {
    var id: UUID
    /// The state of each pane running an agent; a pane with no agent isn't listed.
    var states: [TerminalPaneAgentState]
    /// Connected, with the panes read since it connected. A session that isn't keeps the states it last had.
    var isCurrent: Bool
}

/// Something `schedule` set to run later, which can be called off.
@MainActor
protocol AgentStatusScheduled: AnyObject {
    func cancel()
}

/// Runs the agent status Live Activity from the attached sessions: how many agents are working and how many are
/// waiting, summed over every session, dimmed whenever any of them can't be kept current.
///
/// It starts with the first session that has a pane running an agent, sends an update only when what the island
/// shows changes, and ends when the last session goes. While the app is in the background the activity carries a
/// stale date at the end of the time the app has, so iOS dims it once the app is suspended; while the app keeps
/// running there, connected, it moves the date on shortly before it lapses.
@MainActor
final class AgentStatusActivityController {
    /// How long before the stale date a backgrounded app that is still running moves it on.
    static let refreshLead: TimeInterval = 30

    typealias Schedule = @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> any AgentStatusScheduled

    private let client: any AgentStatusActivityClient
    private let now: () -> Date
    private let schedule: Schedule
    private let log: (StaticString) -> Void

    private var snapshots: [AgentStatusSessionSnapshot] = []
    /// Each session's states from its last current read, which it keeps while it isn't current.
    private var lastCurrentStates: [UUID: [TerminalPaneAgentState]] = [:]
    private var hasEndedLeftovers = false
    private var isRunning = false
    /// The start failed: it isn't tried again until the sessions all go.
    private var startFailed = false
    private var loggedDisabled = false
    private var sent: AgentStatusAttributes.ContentState?
    private var isInBackground = false
    private var backgroundWindow: TimeInterval = 0
    private var staleDate: Date?
    private var refresh: (any AgentStatusScheduled)?
    /// The client's calls, one at a time and in order.
    private var calls: Task<Void, Never>?

    init(
        client: any AgentStatusActivityClient,
        now: @escaping () -> Date = Date.init,
        schedule: @escaping Schedule = AgentStatusActivityController.scheduleOnMain,
        log: @escaping (StaticString) -> Void = { VoiceMuxLog.info(.app, $0) }
    ) {
        self.client = client
        self.now = now
        self.schedule = schedule
        self.log = log
    }

    /// Ends what an earlier launch left behind, so two never show, then follows the sessions.
    func launched() async {
        await client.endAll()
        hasEndedLeftovers = true
        apply()
    }

    func sessionsChanged(_ snapshots: [AgentStatusSessionSnapshot]) {
        self.snapshots = snapshots
        guard hasEndedLeftovers else { return }
        apply()
    }

    /// The app went to the background with `remaining` seconds before iOS may suspend it.
    func appDidEnterBackground(remaining: TimeInterval) {
        isInBackground = true
        backgroundWindow = remaining
        staleDate = now().addingTimeInterval(remaining)
        if isRunning, let sent { send(sent) }
        scheduleRefresh()
    }

    func appWillEnterForeground() {
        isInBackground = false
        refresh?.cancel()
        refresh = nil
        guard staleDate != nil else { return }
        staleDate = nil
        if isRunning, let sent { send(sent) }
    }

    /// Ends the activity, as far as iOS lets a terminating app; a launch ends anything left.
    func appWillTerminate() {
        guard isRunning else { return }
        end()
    }

    /// Waits for the calls made so far, for tests.
    func settle() async {
        await calls?.value
    }

    private func apply() {
        let ids = Set(snapshots.map(\.id))
        lastCurrentStates = lastCurrentStates.filter { ids.contains($0.key) }
        for snapshot in snapshots where snapshot.isCurrent {
            lastCurrentStates[snapshot.id] = snapshot.states
        }
        guard !snapshots.isEmpty else {
            if isRunning { end() }
            startFailed = false
            return
        }
        let states = snapshots.flatMap { lastCurrentStates[$0.id] ?? [] }
        let content = AgentStatusAttributes.ContentState(
            counts: AgentStatusCounts(states: states),
            isCurrent: snapshots.allSatisfy(\.isCurrent)
        )
        if isRunning {
            guard content != sent else { return }
            send(content)
        } else if !states.isEmpty {
            start(content)
        }
    }

    private func start(_ content: AgentStatusAttributes.ContentState) {
        guard !startFailed else { return }
        guard client.areActivitiesEnabled else {
            if !loggedDisabled { log("agentStatus.activitiesDisabled") }
            loggedDisabled = true
            return
        }
        do {
            try client.start(content, staleDate: staleDate)
            isRunning = true
            sent = content
            log("agentStatus.started")
            scheduleRefresh()
        } catch {
            startFailed = true
            log("agentStatus.startFailed")
        }
    }

    private func send(_ content: AgentStatusAttributes.ContentState) {
        sent = content
        let staleDate = staleDate
        enqueue { client in await client.update(content, staleDate: staleDate) }
    }

    private func end() {
        isRunning = false
        sent = nil
        refresh?.cancel()
        refresh = nil
        enqueue { client in await client.end() }
    }

    private func enqueue(_ call: @escaping @MainActor (any AgentStatusActivityClient) async -> Void) {
        let previous = calls
        let client = client
        calls = Task {
            await previous?.value
            await call(client)
        }
    }

    /// While the app runs in the background, connected, the counts stay current: the stale date moves on shortly
    /// before it lapses. A suspended app never gets here, so the date lapses and iOS dims the activity.
    private func scheduleRefresh() {
        refresh?.cancel()
        refresh = nil
        guard isInBackground, isRunning, backgroundWindow > 2 * Self.refreshLead, let staleDate else { return }
        let delay = max(0, staleDate.timeIntervalSince(now()) - Self.refreshLead)
        refresh = schedule(delay) { [weak self] in self?.refreshDue() }
    }

    private func refreshDue() {
        refresh = nil
        guard isInBackground, isRunning, let sent, sent.isCurrent else { return }
        staleDate = now().addingTimeInterval(backgroundWindow)
        send(sent)
        scheduleRefresh()
    }

    static func scheduleOnMain(
        _ delay: TimeInterval, _ action: @escaping @MainActor () -> Void
    ) -> any AgentStatusScheduled {
        AgentStatusTaskScheduled(Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            action()
        })
    }
}

@MainActor
private final class AgentStatusTaskScheduled: AgentStatusScheduled {
    private let task: Task<Void, Never>

    init(_ task: Task<Void, Never>) {
        self.task = task
    }

    func cancel() {
        task.cancel()
    }
}
