import Combine
import CoreGraphics
import Foundation
import GhosttyKit

/// Presents a `TmuxTerminalSession` through the `GhosttyTerminalScreenModeling`
/// boundary so `GhosttySurfaceScreen` renders it.
///
/// Topology mapping: tmux window/pane IDs (UInt64) are mapped to stable UUIDs
/// shared by topology and managed surfaces. The session retains one real pane
/// surface per hydrated pane; the adapter indexes managed surfaces for the
/// active window while the composite viewport presents every visible pane.
@MainActor
final class TmuxTerminalScreenAdapter: ObservableObject {
    /// Declared, not synthesized: the synthesized one reflects over every stored property the first time it's read,
    /// about 30 ms at a terminal's first open. So `@Published` doesn't send here: each shown property sends itself.
    /// `ObservableObject` asks for it nonisolated, as the synthesized one is; the publisher locks its own sends.
    nonisolated(unsafe) let objectWillChange = ObservableObjectPublisher()
    weak var session: TmuxTerminalSession?
    var controller: TmuxSessionController?
    /// tmux's name for each pane (`#{pane_title}`), as the navigation menu shows it.
    private(set) var paneTitles: [TmuxPaneID: String] = [:] { willSet { objectWillChange.send() } }
    /// Whether a titles reply has been read since the terminal started, so the panes' names are known. It changes
    /// with the reply's own send, and sends alone only when the first reply changes nothing else.
    private(set) var hasPaneNames = false
    /// Whether the first titles read failed, so the panes' names won't come from it: the location bar then stops
    /// waiting for them (`GhosttyCarriedLocation`). It sends itself when set, and clears with a read that answers,
    /// inside that read's send.
    private(set) var paneNamesReadFailed = false
    /// Each agent pane's state (`#{@agent_active}`, set by `tmux-agent-status`), asked with the titles.
    private(set) var paneAgentStates: [TmuxPaneID: TerminalPaneAgentState] = [:] {
        willSet { objectWillChange.send() }
    }
    /// Each pane's app (`@voicemux-app-format`, else `#{pane_current_command}`), lowercased and trimmed; it picks
    /// the pane's toolbar profile.
    /// Each pane's window and pane number in tmux, as the menu shows them.
    private(set) var paneIndexes: [TmuxPaneID: TmuxPaneIndex] = [:] { willSet { objectWillChange.send() } }
    private(set) var paneApps: [TmuxPaneID: String] = [:] {
        willSet {
            objectWillChange.send()
            paneAppsSubject.send(newValue)
        }
        // Each surface knows its pane's program: a shell's switches don't wait for a reprint.
        didSet {
            for (paneID, managed) in managedSurfacesByPaneID { managed.foregroundProgram = paneApps[paneID] }
        }
    }
    /// `paneApps` as `$paneApps` gave it: the current value on subscribing, then each new one before it lands.
    var paneAppsPublisher: AnyPublisher<[TmuxPaneID: String], Never> { paneAppsSubject.eraseToAnyPublisher() }
    private let paneAppsSubject = CurrentValueSubject<[TmuxPaneID: String], Never>([:])
    /// How many `join-pane`s tmux has refused, for the menu's pending Move.
    private(set) var paneMoveFailures = 0 { willSet { objectWillChange.send() } }
    /// The server's prefix keys and prefix table, read at each attach; nil until the first read.
    var tmuxKeyTable: TmuxPrefixKeyTable? { willSet { objectWillChange.send() } }
    /// The server's `@voicemux-app-format`, set from its tmux config; the caller refreshes the titles after.
    var appFormat: String?
    /// Logs the titles query failing once until it succeeds again.
    var queryFailures = RepeatedFailureFilter { error in
        VoiceMuxLog.error(.tmux, "paneApps.queryFailed", ["command": "list-panes"], error: error)
    }
    /// Runs `paneTitlesCommand`; tests replace it, the app asks the session's controller.
    var paneTitlesQuery: (@MainActor (String) async throws -> String)?
    var isRefreshingPaneTitles = false
    var needsPaneTitlesRefresh = false

    /// The last topology emitted by `session.$topology`. All adapter reads go
    /// through this value, never `session.topology`: `@Published` emits from
    /// `willSet`, so reading the property inside a sink returns the previous
    /// snapshot and the projection lags one topology update behind.
    var latestTopology: TmuxSessionController.TopologySnapshot?
    /// The menu's other-clients query has failed and been logged; later failures aren't.
    var hasLoggedOtherClientsFailure = false
    var identities = TmuxTerminalIdentityRegistry()

    var managedSurfacesByPaneID: [TmuxPaneID: GhosttyManagedSurface] = [:]
    /// The panes on their alternate screen (`TmuxAlternateScreenMonitor`), told to each pane's surface.
    var alternatePaneIDs: Set<TmuxPaneID> = []
    /// The rows a full-screen program gets (`TmuxClientSizePolicy.rowsOnAlternateScreen`), told to each pane's surface.
    var alternateScreenRows: UInt32?
    var activeManagedSurface: GhosttyManagedSurface?
    var activeManagedPaneID: TmuxPaneID?
    var pendingFocusedPaneID: TmuxPaneID?
    var initialViewportHandler: ((CGSize, CGFloat, Bool) -> Void)?
    var viewportStabilityHandler: ((Bool) -> Void)?
    var bottomCoverHandler: ((CGFloat) -> Void)?
    var latestViewportMeasurement: GhosttyTerminalViewportMeasurement?
    var cachedTopologySnapshot = GhosttyRuntimeSurfaceTopologySnapshot.empty

    lazy var commandFailure = GhosttyTerminalNotice { [weak self] in
        self?.objectWillChange.send()
    }

    private var subscriptions: [AnyCancellable] = []

    /// Connects the adapter to a live session. Called once, right after the
    /// session is created.
    func activate(
        session: TmuxTerminalSession,
        zoomMultipaneWindowsByDefault: Bool = false,
        predictsTyping: Bool = true,
        initialViewportHandler: @escaping (CGSize, CGFloat, Bool) -> Void,
        viewportStabilityHandler: @escaping (Bool) -> Void,
        bottomCoverHandler: @escaping (CGFloat) -> Void = { _ in }
    ) {
        self.session = session
        self.controller = session.controller
        setZoomMultipaneWindowsByDefault(zoomMultipaneWindowsByDefault)
        setPredictsTyping(predictsTyping)
        self.initialViewportHandler = initialViewportHandler
        self.viewportStabilityHandler = viewportStabilityHandler
        self.bottomCoverHandler = bottomCoverHandler

        observeTopology(of: session)
        observeFailuresAndRedraws(of: session)
    }

    /// Follows the session's state, topology and pane surfaces.
    private func observeTopology(of session: TmuxTerminalSession) {
        session.$state
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &subscriptions)
        session.$topology
            .sink { [weak self] topology in
                guard let self, let session = self.session else { return }
                self.latestTopology = topology
                self.rebuildTopologySnapshot()
                self.reconcileManagedSurfaces(
                    sessionSurfaces: session.surfacesByPaneID,
                    topology: topology
                )
                // The breadcrumb names the pane by its title, so follow every topology change.
                if topology != nil { self.refreshPaneTitles() }
                self.objectWillChange.send()
            }
            .store(in: &subscriptions)
        session.$surfacesByPaneID
            .sink { [weak self] surfaces in
                guard let self else { return }
                self.reconcileManagedSurfaces(
                    sessionSurfaces: surfaces,
                    topology: self.latestTopology
                )
                self.objectWillChange.send()
            }
            .store(in: &subscriptions)
    }

    /// Follows the session's viewport, failed requests, presentation and transport.
    private func observeFailuresAndRedraws(of session: TmuxTerminalSession) {
        session.$viewportMeasurement
            .sink { [weak self] measurement in
                self?.latestViewportMeasurement = measurement
                self?.objectWillChange.send()
            }
            .store(in: &subscriptions)
        session.$lastFailedRequest
            .sink { [weak self] request in
                guard let request else { return }
                if request == .selectPane {
                    self?.cancelPendingPaneFocus()
                }
                if request == .joinPane {
                    self?.paneMoveFailures += 1
                }
                self?.presentCommandFailure(for: request)
            }
            .store(in: &subscriptions)
        session.$presentationRevision
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &subscriptions)
        session.$transportFailure
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &subscriptions)
    }

    func invalidate() {
        subscriptions.removeAll()
        managedSurfacesByPaneID.removeAll()
        activeManagedSurface = nil
        activeManagedPaneID = nil
        pendingFocusedPaneID = nil
        session = nil
        controller = nil
        initialViewportHandler = nil
        viewportStabilityHandler = nil
        bottomCoverHandler = nil
        latestViewportMeasurement = nil
        latestTopology = nil
        cachedTopologySnapshot = Self.emptyTopologySnapshot
    }

    func tmuxPaneID(for surfaceID: UUID) -> TmuxPaneID? {
        let paneID = identities.paneID(for: surfaceID)
        guard let paneID,
              latestTopology?.panes.contains(where: { $0.id == paneID }) == true
        else { return nil }
        return paneID
    }

    /// The UUID the screen knows `paneID` by, nil when the pane isn't in the session's topology.
    func surfaceID(forPane paneID: TmuxPaneID) -> UUID? {
        guard latestTopology?.panes.contains(where: { $0.id == paneID }) == true else { return nil }
        return identities.surfaceID(for: paneID)
    }

    /// The UUID the screen knows `windowID` by, nil when the window isn't in the session's topology.
    func topLevelID(forWindow windowID: TmuxWindowID) -> UUID? {
        guard latestTopology?.windows.contains(where: { $0.id == windowID }) == true else { return nil }
        return identities.surfaceID(for: windowID)
    }

    /// The UUID of the surface that takes input for `paneID`: a pane of the window on screen whose
    /// renderer is up. Nil for any other pane.
    func inputSurfaceID(forPane paneID: TmuxPaneID) -> UUID? {
        guard let managed = managedSurfacesByPaneID[paneID], managed.rendererIsAvailable else { return nil }
        return managed.id
    }

    // MARK: Command failures

    private func presentCommandFailure(for request: TmuxSessionController.Request) {
        let label = Self.failureLabel(for: request)
        VoiceMuxLog.error(.tmux, "command.failed", ["request": label])
        commandFailure.presentFailure("Couldn’t \(Self.failurePhrase(for: request))")
    }
}

private extension TmuxTerminalScreenAdapter {
    /// What a command failure's notice calls the request.
    static func failureLabel(for request: TmuxSessionController.Request) -> String {
        switch request {
        case .newWindow: "new window"
        case .renameWindow: "rename window"
        case .splitPane: "split pane"
        case .closePane: "close pane"
        case .closeWindow: "close window"
        case .selectWindow: "select window"
        case .selectPane: "select pane"
        case .zoomPane: "zoom pane"
        case .resizePane: "resize pane"
        case .copyMode: "copy mode"
        case .setClientSize: "resize"
        case .sendInput: "input"
        case .joinPane: "move pane"
        case .moveWindow: "move window"
        case .swapWindow: "swap windows"
        case .selectLayout: "layout"
        case .renamePane: "rename pane"
        }
    }
}

// MARK: - Pane titles

extension TmuxTerminalScreenAdapter {
    /// Asks tmux for every pane's name in the session, for the breadcrumb and the menu's pane rows.
    /// Requests made while one is in flight coalesce into one more after it.
    func refreshPaneTitles() {
        guard !isRefreshingPaneTitles else {
            needsPaneTitlesRefresh = true
            return
        }
        guard let query = paneTitlesQueryToRun else { return }
        isRefreshingPaneTitles = true
        let command = Self.paneTitlesCommand(appFormat: appFormat)
        Task { [weak self] in
            var reply: String?
            do {
                reply = try await query(command)
            } catch {
                if let self { self.queryFailures.failed(error) }
            }
            guard let self else { return }
            if reply != nil { self.queryFailures.recovered() }
            self.isRefreshingPaneTitles = false
            if let reply {
                self.applyPaneTitles(reply)
            } else if !self.hasPaneNames, !self.paneNamesReadFailed {
                self.objectWillChange.send()
                self.paneNamesReadFailed = true
            }
            if self.needsPaneTitlesRefresh {
                self.needsPaneTitlesRefresh = false
                self.refreshPaneTitles()
            }
        }
    }

    /// The test's query when it set one, else the controller's; nil with neither.
    private var paneTitlesQueryToRun: (@MainActor (String) async throws -> String)? {
        if let paneTitlesQuery { return paneTitlesQuery }
        guard let controller else { return nil }
        return { try await controller.run($0) }
    }

    /// Publishes what a titles reply says of each pane, each only when it changed.
    private func applyPaneTitles(_ reply: String) {
        let namesWereUnknown = !hasPaneNames
        hasPaneNames = true
        // Rides the send for the names becoming known, as hasPaneNames does.
        paneNamesReadFailed = false
        let apps = Self.parsePaneApps(reply), indexes = Self.parsePaneIndexes(reply)
        let titles = Self.parsePaneTitles(reply), states = Self.parsePaneAgentStates(reply)
        let changes = apps != paneApps || indexes != paneIndexes || titles != paneTitles || states != paneAgentStates
        if apps != paneApps { paneApps = apps }
        if indexes != paneIndexes { paneIndexes = indexes }
        if titles != paneTitles { paneTitles = titles }
        if states != paneAgentStates { paneAgentStates = states }
        if namesWereUnknown, !changes { objectWillChange.send() }
    }

    /// A pane's agent state as its subscription reports it (`TmuxAgentStateMonitor`); nil for no agent. It rides
    /// the property's own send, and a state the adapter already has sends nothing.
    func applyAgentState(_ state: TerminalPaneAgentState?, to paneID: TmuxPaneID) {
        guard paneAgentStates[paneID] != state else { return }
        paneAgentStates[paneID] = state
    }

    /// A pane's app read on its own, as the fallback poll does for the focused pane.
    func applyPolledApp(_ app: String, to paneID: TmuxPaneID) {
        guard paneApps[paneID] != app else { return }
        paneApps[paneID] = app
    }
}
