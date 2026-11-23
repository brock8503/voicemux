import Combine
import Foundation

/// The one list of what the terminal on screen outlines for the agent: the request under review and the tool
/// calls running or just run.
///
/// An action stays listed while it runs, and after it ends until both `minimumVisible` has passed since it
/// started and `linger` since it ended, so a 20 ms read is still seen. An approval follows
/// `AgentApprovalCoordinator.reviewRequest` and wins over any action on the same target.
///
/// `highlights` is for the screen `screen` returns: approvals only when they may run in the session on screen,
/// actions only when they act on the server, in the session and window on screen. Actions elsewhere are what `offscreen`
/// returns, for the off-screen chip, so none is ever outlined on a pane of the shown window that only shares
/// its index. Call `screenChanged()` when the shown session or window changes.
@MainActor final class AgentHighlightModel: ObservableObject {
    static let defaultLinger: Duration = .seconds(1)
    static let lingerEnvironmentKey = "REMUX_UI_TEST_AGENT_HIGHLIGHT_LINGER_MS"

    @Published private(set) var highlights: [AgentHighlight] = []

    /// One run of a call: a call id the agent reuses starts a new run.
    private struct Run: Hashable {
        let id: String
        let startedAt: ContinuousClock.Instant

        init(_ action: AgentAction) {
            id = action.id
            startedAt = action.startedAt
        }
    }

    /// An action the model still lists, and how far through its visible time it is.
    private struct Entry {
        var action: AgentAction
        var minimumPassed = false
        var lingerPassed = false
        var timers: [Task<Void, Never>] = []

        var isOver: Bool { action.endedAt != nil && minimumPassed && lingerPassed }
    }

    private let screen: @MainActor () -> AgentScreenState
    private let clock: any Clock<Duration>
    private let minimumVisible: Duration
    private let linger: Duration
    /// The actions listed, in the order they started.
    private var entries: [Entry] = []
    /// The actions the tracker still keeps whose time to be seen is over, so they aren't listed again.
    private var over: Set<Run> = []
    /// The request under review, as last published.
    private var reviewRequest: AgentApprovalRequest?
    private var observations: [AnyCancellable] = []

    /// `screen` is the screen on show, read whenever the list is worked out.
    init(
        tracker: AgentActivityTracker,
        approvals: AgentApprovalCoordinator,
        screen: @escaping @MainActor () -> AgentScreenState,
        clock: any Clock<Duration> = ContinuousClock(),
        minimumVisible: Duration = .milliseconds(600),
        linger: Duration = AgentHighlightModel.defaultLinger
    ) {
        self.screen = screen
        self.clock = clock
        self.minimumVisible = minimumVisible
        self.linger = linger
        // Both publish before the value lands, so the new value is used rather than read back.
        observations.append(approvals.$reviewRequest.sink { [weak self] request in
            self?.reviewRequest = request
            self?.publish()
        })
        observations.append(tracker.$actions.sink { [weak self] actions in self?.track(actions) })
    }

    deinit {
        MainActor.assumeIsolated {
            for entry in entries { entry.timers.forEach { $0.cancel() } }
        }
    }

    /// Works the list out again for the screen now on show.
    func screenChanged() {
        publish()
    }

    /// The newest action listed that acts somewhere other than `shownSession`, or another window of it than
    /// `shownWindow` (a window index, as the terminal shows it). Nil when every action is on screen.
    ///
    /// Actions name windows by id (`@2`), so `shownWindow` is matched to an id through the windows of the
    /// screen on show. A nil `shownWindow` matches any window of `shownSession`. The server is the one on screen
    /// (none on Home), since session names and tmux ids repeat across servers.
    func offscreen(shownSession: String?, shownWindow: String?) -> AgentHighlight? {
        let state = terminalState
        let shownWindowID = shownWindow.map { index in
            state?.windows.first { $0.index.map(String.init) == index }?.id ?? index
        }
        let visible = actionHighlights(where: {
            !Self.isShown($0, server: state?.server, session: shownSession, windowID: shownWindowID)
        })
        return visible.last
    }

    /// The linger UI tests ask for with `REMUX_UI_TEST_AGENT_HIGHLIGHT_LINGER_MS` (DEBUG and live UI testing
    /// builds only), else `defaultLinger`.
    static func linger(environment: [String: String] = ProcessInfo.processInfo.environment) -> Duration {
#if DEBUG || REMUX_LIVE_UI_TESTING
        if let value = environment[lingerEnvironmentKey].flatMap(Int.init), value >= 0 {
            return .milliseconds(value)
        }
#endif
        return defaultLinger
    }

    // MARK: - Actions

    private func track(_ actions: [AgentAction]) {
        over.formIntersection(actions.map(Run.init))
        var next: [Entry] = []
        for action in actions where !over.contains(Run(action)) {
            if var entry = entries.first(where: { $0.action.id == action.id }), Run(entry.action) == Run(action) {
                if entry.action.endedAt == nil, action.endedAt != nil { startLinger(&entry) }
                entry.action = action
                next.append(entry)
            } else {
                entries.first { $0.action.id == action.id }?.timers.forEach { $0.cancel() }
                var entry = Entry(action: action)
                entry.timers.append(timer(after: minimumVisible, for: action) { $0.minimumPassed = true })
                if action.endedAt != nil { startLinger(&entry) }
                next.append(entry)
            }
        }
        // An action the tracker dropped is over as far as it knows: it lingers like one that ended.
        for var entry in entries where !next.contains(where: { $0.action.id == entry.action.id }) {
            if entry.action.endedAt == nil {
                entry.action.endedAt = .now
                startLinger(&entry)
            }
            next.append(entry)
        }
        over.formUnion(next.filter(\.isOver).map { Run($0.action) })
        entries = next.filter { !$0.isOver }
        publish()
    }

    private func startLinger(_ entry: inout Entry) {
        entry.timers.append(timer(after: linger, for: entry.action) { $0.lingerPassed = true })
    }

    /// Applies `mark` to `action`'s entry once `duration` has passed on the clock, from now.
    private func timer(after duration: Duration, for action: AgentAction, mark: @escaping (inout Entry) -> Void) -> Task<Void, Never> {
        let sleep = clock.sleeper(for: duration)
        let run = Run(action)
        return Task { [weak self] in
            guard (try? await sleep()) != nil else { return }
            guard let self, let index = self.entries.firstIndex(where: { Run($0.action) == run }) else { return }
            mark(&self.entries[index])
            if self.entries[index].isOver {
                self.entries.remove(at: index)
                self.over.insert(run)
                self.publish()
            }
        }
    }

    // MARK: - The list

    private var terminalState: AgentTerminalState? {
        guard case .terminal(let state) = screen() else { return nil }
        return state
    }

    private func publish() {
        let state = terminalState
        let shownScope = state.map { AgentApprovalScope(server: $0.server, session: $0.session) }
        let approvalHighlights = AgentHighlight.approvals(request: reviewRequest, shownScope: shownScope)
        let approvedTargets = approvalHighlights.compactMap(\.target)
        let actionHighlights = actionHighlights(where: { target in
            guard let state else { return false }
            return Self.isShown(target, server: state.server, session: state.session, windowID: state.focusedWindow)
        }).filter { highlight in
            highlight.target.map { !approvedTargets.contains($0) } ?? true
        }
        let next = approvalHighlights + actionHighlights
        if next != highlights { highlights = next }
    }

    private func actionHighlights(where isIncluded: (AgentActionTarget) -> Bool) -> [AgentHighlight] {
        entries.map(\.action).filter { isIncluded($0.target) }.map(Self.highlight(for:))
    }

    /// Whether `target` acts on `server`, in `session`, in the window `windowID` names. A target with no window (a
    /// session-wide action) is in every window of its session, and a nil `windowID` matches every window. A
    /// session of the same name on another server is somewhere else: its ids name other panes and windows.
    private static func isShown(_ target: AgentActionTarget, server: String?, session: String?, windowID: String?) -> Bool {
        guard target.server == server, target.session == session else { return false }
        guard let window = target.window, let windowID else { return true }
        return window == windowID
    }

    private static func highlight(for action: AgentAction) -> AgentHighlight {
        let target: AgentApprovalTarget? = if let pane = action.target.pane {
            .pane(pane)
        } else if let window = action.target.window {
            .window(window)
        } else {
            nil
        }
        return AgentHighlight(
            id: AgentHighlight.actionID(action.id),
            target: target,
            style: .action,
            label: action.verb,
            verb: action.verb,
            animation: animation(for: action.tool),
            isTyping: action.tool == "type_text" || action.tool == "send_keys",
            session: action.target.session
        )
    }

    private static func animation(for tool: String) -> AgentHighlightAnimation {
        switch tool {
        case "new_window", "focus_window", "rename_window": .tabPulse
        case "split_pane", "zoom_pane": .paneFlash
        default: .none
        }
    }
}

private extension Clock where Duration == Swift.Duration {
    /// A wait until `duration` from now, its deadline fixed before it is first awaited.
    func sleeper(for duration: Duration) -> @Sendable () async throws -> Void {
        let deadline = now.advanced(by: duration)
        return { try await self.sleep(until: deadline, tolerance: nil) }
    }
}
