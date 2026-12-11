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
    private weak var session: TmuxTerminalSession?
    private var controller: TmuxSessionController?
    /// tmux's name for each pane (`#{pane_title}`), as the navigation menu shows it.
    @Published private(set) var paneTitles: [TmuxPaneID: String] = [:]
    /// Each agent pane's state (`#{@agent_active}`, set by `tmux-agent-status`), asked with the titles.
    @Published private(set) var paneAgentStates: [TmuxPaneID: TerminalPaneAgentState] = [:]
    /// Each pane's app (`@voicemux-app-format`, else `#{pane_current_command}`), lowercased and trimmed; it picks
    /// the pane's toolbar profile.
    /// Each pane's window and pane number in tmux, as the menu shows them.
    @Published private(set) var paneIndexes: [TmuxPaneID: TmuxPaneIndex] = [:]
    @Published private(set) var paneApps: [TmuxPaneID: String] = [:] {
        // Each surface knows its pane's program: a shell's switches don't wait for a reprint.
        didSet {
            for (paneID, managed) in managedSurfacesByPaneID { managed.foregroundProgram = paneApps[paneID] }
        }
    }
    /// How many `join-pane`s tmux has refused, for the menu's pending Move.
    @Published private(set) var paneMoveFailures = 0
    /// The server's prefix keys and prefix table, read at each attach; nil until the first read.
    @Published var tmuxKeyTable: TmuxPrefixKeyTable?
    /// The server's `@voicemux-app-format`, set from its tmux config; the caller refreshes the titles after.
    var appFormat: String?
    /// Logs the titles query failing once until it succeeds again.
    var queryFailures = RepeatedFailureFilter { error in
        VoiceMuxLog.error(.tmux, "paneApps.queryFailed", ["command": "list-panes"], error: error)
    }
    /// Runs `paneTitlesCommand`; tests replace it, the app asks the session's controller.
    var paneTitlesQuery: (@MainActor (String) async throws -> String)?
    private var isRefreshingPaneTitles = false
    private var needsPaneTitlesRefresh = false

    /// The last topology emitted by `session.$topology`. All adapter reads go
    /// through this value, never `session.topology`: `@Published` emits from
    /// `willSet`, so reading the property inside a sink returns the previous
    /// snapshot and the projection lags one topology update behind.
    private var latestTopology: TmuxSessionController.TopologySnapshot?
    /// The menu's other-clients query has failed and been logged; later failures aren't.
    private var hasLoggedOtherClientsFailure = false
    private var identities = TmuxTerminalIdentityRegistry()

    private var managedSurfacesByPaneID: [TmuxPaneID: GhosttyManagedSurface] = [:]
    /// The panes on their alternate screen (`TmuxAlternateScreenMonitor`), told to each pane's surface.
    private var alternatePaneIDs: Set<TmuxPaneID> = []
    private var activeManagedSurface: GhosttyManagedSurface?
    private var activeManagedPaneID: TmuxPaneID?
    private var pendingFocusedPaneID: TmuxPaneID?
    private var initialViewportHandler: ((CGSize, CGFloat, Bool) -> Void)?
    private var viewportStabilityHandler: ((Bool) -> Void)?
    private var bottomCoverHandler: ((CGFloat) -> Void)?
    private var latestViewportMeasurement: GhosttyTerminalViewportMeasurement?
    private var cachedTopologySnapshot = GhosttyRuntimeSurfaceTopologySnapshot.empty

    private lazy var commandFailure = GhosttyTerminalNotice { [weak self] in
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

    // MARK: Topology synthesis

    private static var emptyTopologySnapshot: GhosttyRuntimeSurfaceTopologySnapshot {
        GhosttyRuntimeSurfaceTopologySnapshot.empty
    }

    private var topologySnapshot: GhosttyRuntimeSurfaceTopologySnapshot {
        cachedTopologySnapshot
    }

    private var terminalViewportPresentationProjection:
        GhosttyTerminalViewportPresentationProjection
    {
        guard let topology = latestTopology,
              let activeWindowID = topology.activeWindowID,
              let window = topology.windows.first(where: { $0.id == activeWindowID })
        else {
            return GhosttyTerminalViewportPresentationProjection(
                windowGrid: nil,
                cellMetrics: latestViewportMeasurement?.cellMetrics,
                panes: [],
                paneLines: [],
                focusedSurfaceID: activeManagedSurface?.id,
                isServerZoomed: false,
                windowCount: latestTopology?.windows.count ?? 0
            )
        }

        let fullWindowFrame = GhosttyTerminalGridRect(
            x: 0,
            y: 0,
            columns: window.width,
            rows: window.height
        )
        let focusedPaneID = effectiveFocusedPaneID
        let panes = topology.panes
            .filter { $0.windowID == activeWindowID }
            .sorted { lhs, rhs in
                (lhs.y, lhs.x, lhs.id) < (rhs.y, rhs.x, rhs.id)
            }
            .map { pane in
                let surfaceID = identities.surfaceID(for: pane.id)
                let normalFrame = GhosttyTerminalGridRect(
                    x: pane.x,
                    y: pane.y,
                    columns: pane.width,
                    rows: pane.height
                )
                let isFocused = pane.id == focusedPaneID
                return GhosttyTerminalViewportPresentationProjection.Pane(
                    id: surfaceID,
                    normalFrame: normalFrame,
                    visibleFrame: window.zoomed
                        ? (isFocused ? fullWindowFrame : nil)
                        : normalFrame,
                    isFocused: isFocused,
                    currentCommand: pane.currentCommand,
                    currentPath: pane.currentPath
                )
            }

        return GhosttyTerminalViewportPresentationProjection(
            windowGrid: GhosttyTerminalGridSize(
                columns: window.width,
                rows: window.height
            ),
            cellMetrics: latestViewportMeasurement?.cellMetrics,
            panes: panes,
            paneLines: GhosttyPaneSeparatorLayout.lines(for: panes, outlinesFocusedPane: true),
            paneOutline: GhosttyPaneSeparatorLayout.outline(for: panes),
            focusedSurfaceID: activeManagedSurface?.id,
            isServerZoomed: window.zoomed,
            windowCount: topology.windows.count,
            paneSeparators: GhosttyPaneSeparatorLayout.segments(for: panes.compactMap { pane in
                pane.visibleFrame.map { GhosttyPaneSeparatorLayout.Pane(id: pane.id, frame: $0) }
            })
        )
    }

    private func rebuildTopologySnapshot() {
        guard let topology = latestTopology else {
            cachedTopologySnapshot = Self.emptyTopologySnapshot
            return
        }

        let topLevels = topology.windows.map { window in
            let paneIDs = topology.panes
                .filter { $0.windowID == window.id }
                .sorted { lhs, rhs in
                    (lhs.y, lhs.x, lhs.id) < (rhs.y, rhs.x, rhs.id)
                }
                .map { identities.surfaceID(for: $0.id) }
            return GhosttyTopLevelSurface(
                id: identities.surfaceID(for: window.id),
                name: window.name,
                leafIDs: paneIDs,
                focusedLeafID: window.activePaneID.map { identities.surfaceID(for: $0) }
            )
        }

        cachedTopologySnapshot = GhosttyRuntimeSurfaceTopologySnapshot(
            topLevels: topLevels,
            selectedTopLevelID: topology.activeWindowID.map { identities.surfaceID(for: $0) }
        )
    }

    private var runtimePhase: GhosttyTerminalRuntimePhase {
        guard let session else {
            return .failed(message: "terminal session unavailable", reason: nil)
        }
        switch session.state {
        case .attaching, .syncing:
            return .starting
        case .ready:
            return .running
        case .detached(nil):
            if let failure = session.transportFailure {
                return .failed(message: failure.message, reason: failure)
            }
            // Pre-connect; the first connect is imminent.
            return .starting
        case .detached(.some(let reason)):
            let mapped = reason.terminalDisconnectReason
            return .failed(message: mapped.message, reason: mapped)
        case .closed(let reason):
            let mapped = reason.terminalDisconnectReason
            return .failed(message: mapped.message, reason: mapped)
        }
    }

    private var isTransportWritable: Bool {
        session?.state == .ready
    }

    /// The panes on their alternate screen changed: each pane's surface shows its screen from the top, with no slide.
    func setAlternatePanes(_ paneIDs: Set<TmuxPaneID>) {
        alternatePaneIDs = paneIDs
        for (paneID, managed) in managedSurfacesByPaneID {
            managed.isOnAlternateScreen = paneIDs.contains(paneID)
        }
    }

    // MARK: Managed surface lifecycle

    private func reconcileManagedSurfaces(
        sessionSurfaces: [TmuxPaneID: TmuxPaneSurface],
        topology: TmuxSessionController.TopologySnapshot?
    ) {
        guard let topology, let activeWindowID = topology.activeWindowID else {
            managedSurfacesByPaneID.removeAll()
            activeManagedSurface = nil
            activeManagedPaneID = nil
            pendingFocusedPaneID = nil
            return
        }

        let activePaneIDs = Set(
            topology.panes.lazy
                .filter { $0.windowID == activeWindowID }
                .map(\.id)
        )
        managedSurfacesByPaneID = managedSurfacesByPaneID.filter {
            activePaneIDs.contains($0.key) && sessionSurfaces[$0.key] != nil
        }

        for paneID in activePaneIDs.sorted() {
            guard managedSurfacesByPaneID[paneID] == nil,
                  let paneSurface = sessionSurfaces[paneID]
            else { continue }
            let managed = makeManagedSurface(for: paneSurface)
            managed.isOnAlternateScreen = alternatePaneIDs.contains(paneID)
            managed.foregroundProgram = paneApps[paneID]
            managedSurfacesByPaneID[paneID] = managed
        }
        let serverFocusedPaneID = topology.windows
            .first(where: { $0.id == activeWindowID })?
            .activePaneID
        if pendingFocusedPaneID == serverFocusedPaneID
            || pendingFocusedPaneID.map({ !activePaneIDs.contains($0) }) == true {
            pendingFocusedPaneID = nil
        }
        let focusedPaneID = Self.resolvedFocusedPaneID(
            server: serverFocusedPaneID,
            pending: pendingFocusedPaneID,
            activePaneIDs: activePaneIDs
        )
        activeManagedPaneID = focusedPaneID
        activeManagedSurface = focusedPaneID.flatMap { managedSurfacesByPaneID[$0] }
    }

    private var effectiveFocusedPaneID: TmuxPaneID? {
        guard let topology = latestTopology,
              let activeWindowID = topology.activeWindowID
        else {
            return nil
        }
        let activePaneIDs = Set(
            topology.panes.lazy
                .filter { $0.windowID == activeWindowID }
                .map(\.id)
        )
        let serverFocusedPaneID = topology.windows
            .first(where: { $0.id == activeWindowID })?
            .activePaneID
        return Self.resolvedFocusedPaneID(
            server: serverFocusedPaneID,
            pending: pendingFocusedPaneID,
            activePaneIDs: activePaneIDs
        )
    }

    static func resolvedFocusedPaneID(
        server: TmuxPaneID?,
        pending: TmuxPaneID?,
        activePaneIDs: Set<TmuxPaneID>
    ) -> TmuxPaneID? {
        if let pending, activePaneIDs.contains(pending) { return pending }
        if let server, activePaneIDs.contains(server) { return server }
        return nil
    }

    private func cancelPendingPaneFocus() {
        guard pendingFocusedPaneID != nil else { return }
        pendingFocusedPaneID = nil
        reconcileManagedSurfaces(
            sessionSurfaces: session?.surfacesByPaneID ?? [:],
            topology: latestTopology
        )
        objectWillChange.send()
    }

    private func makeManagedSurface(
        for paneSurface: TmuxPaneSurface
    ) -> GhosttyManagedSurface {
        let paneID = paneSurface.paneID
        let surfaceID = identities.surfaceID(for: paneID)
        let wasAlreadyWrapped = paneSurface.renderer.managedSurface != nil
        let managed = paneSurface.screenSurface(id: surfaceID)
        if wasAlreadyWrapped {
            // Output reaches a pane of a hidden window without refreshing its scroll state: tmux
            // refreshes only the active pane as output arrives.
            managed.refreshInteractionState()
        } else {
            GhosttyRuntimeTrace.flowEventIfActive(
                GhosttyRuntimeTrace.paneSwitchFlow,
                event: "presentation.managedSurface.ready",
                fields: [
                    "pane": "\(paneID)",
                    "surface": String(describing: paneSurface.renderer.rawSurface),
                    "surface_uuid": managed.id.uuidString,
                ]
            )
        }
        return managed
    }

    private func managedSurface(for id: UUID) -> GhosttyManagedSurface? {
        guard let paneID = identities.paneID(for: id) else { return nil }
        return managedSurfacesByPaneID[paneID]
    }

    private var focusedManagedSurface: GhosttyManagedSurface? {
        activeManagedSurface
    }

    // MARK: Command failures

    private func presentCommandFailure(for request: TmuxSessionController.Request) {
        let label = Self.failureLabel(for: request)
        VoiceMuxLog.error(.tmux, "command.failed", ["request": label])
        commandFailure.presentFailure("tmux: \(label) failed")
    }

    private static func failureLabel(for request: TmuxSessionController.Request) -> String {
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

// MARK: - GhosttyTerminalScreenModeling

extension TmuxTerminalScreenAdapter: GhosttyTerminalScreenModeling {
    func prepareInitialViewport(
        size: CGSize,
        scale: CGFloat,
        claimActiveViewport: Bool
    ) {
        initialViewportHandler?(size, scale, claimActiveViewport)
    }

    var terminalScreenPresentationProjection: GhosttyTerminalScreenPresentationProjection {
        GhosttyTerminalPresentationProjector.terminalScreenPresentationProjection(
            phase: runtimePhase,
            transportWritable: isTransportWritable,
            commandFailureMessage: commandFailure.failureMessage,
            debugStatus: stateTraceLabel,
            registryDebugSummary: "tmux session stack",
            presentedSurfaceID: activeManagedSurface?.id,
            snapshot: topologySnapshot,
            viewportProjection: terminalViewportPresentationProjection,
            selectedPanePresentation: session?.presentation(for: effectiveFocusedPaneID) ?? .pending,
            isShown: session?.isSelected ?? false,
            sessionHasDrawn: session?.hasDrawnAPane ?? false
        )
    }

    var terminalInteractionProjection: GhosttyTerminalInteractionProjection {
        GhosttyTerminalPresentationProjector.terminalInteractionProjection(
            phase: runtimePhase,
            presentedSurfaceID: activeManagedSurface?.id,
            snapshot: topologySnapshot,
            selectedPanePresentation: session?.presentation(for: effectiveFocusedPaneID) ?? .pending
        )
    }

    /// Where each pane on screen is scrolled, for a reconnect's new terminal to open at the same place.
    func scrollPositionsByPane() -> [TmuxPaneID: GhosttyKeptScrollAnchor] {
        managedSurfacesByPaneID.mapValues(\.keptScrollAnchor)
    }

    /// Opens each pane at the position the previous terminal of the same pane had; panes it had no position
    /// for stay at the bottom. Returns true while some pane's rows are still to come (its history hasn't come
    /// back yet); `whenSettled` is then called once every such pane has them on screen, or has stopped waiting.
    @discardableResult
    func restoreScrollPositions(
        _ positions: [TmuxPaneID: GhosttyKeptScrollAnchor],
        whenSettled: @escaping (GhosttyManagedSurface.AnchorSettlement) -> Void = { _ in }
    ) -> Bool {
        var awaiting: [TmuxPaneID: GhosttyManagedSurface] = [:]
        for (paneID, position) in positions {
            guard let surface = managedSurfacesByPaneID[paneID] else { continue }
            if surface.restore(position) { awaiting[paneID] = surface }
        }
        guard !awaiting.isEmpty else { return false }
        var remaining = Set(awaiting.keys)
        // Released if any pane stopped waiting without its rows; found only when every one found them.
        var outcome = GhosttyManagedSurface.AnchorSettlement.found
        for (paneID, surface) in awaiting {
            surface.onAnchorSettled = { [weak surface] settlement in
                surface?.onAnchorSettled = nil
                guard remaining.remove(paneID) != nil else { return }
                if case .released = settlement { outcome = settlement }
                if remaining.isEmpty { whenSettled(outcome) }
            }
        }
        return true
    }

    var terminalManagedSurfaceLookup: GhosttyManagedSurfaceLookup {
        GhosttyManagedSurfaceLookup { [weak self] id in
            self?.managedSurface(for: id)
        }
    }

    var commandFailureEvent: GhosttyTerminalCommandFailureEvent? {
        commandFailure.event
    }

    var stateTraceLabel: String {
        guard let session else { return "released" }
        return switch session.state {
        case .detached: "detached"
        case .attaching: "attaching"
        case .syncing: "syncing"
        case .ready: "ready"
        case .closed: "closed"
        }
    }

    func setViewportStabilityHint(stable: Bool) {
        viewportStabilityHandler?(stable)
    }

    func noteBottomCover(_ points: CGFloat) {
        bottomCoverHandler?(points)
    }

    // MARK: Input routing

    private func preflightFocusedInput() -> FocusedTerminalInputSubmissionResult? {
        guard isTransportWritable else { return .transportUnavailable }
        guard focusedManagedSurface != nil else { return .noFocusedSurface }
        guard session?.presentation(for: effectiveFocusedPaneID) == .ready else { return .surfaceRejected }
        return nil
    }

    var holdsTmuxPrefixKey: Bool { true }

    var focusedInputSurfaceID: UUID? {
        guard preflightFocusedInput() == nil else { return nil }
        return focusedManagedSurface?.id
    }

    func sendInputToFocusedSurface(_ text: String) -> FocusedTerminalInputSubmissionResult {
        if let preflight = preflightFocusedInput() { return preflight }
        return focusedManagedSurface?.sendInput(text) ?? .noFocusedSurface
    }

    func sendPasteToFocusedSurface(_ text: String) -> FocusedTerminalInputSubmissionResult {
        if let preflight = preflightFocusedInput() { return preflight }
        return sendPaste(text, toPane: activeManagedPaneID)
    }

    func sendPaste(_ text: String, to surfaceID: UUID) -> FocusedTerminalInputSubmissionResult {
        guard isTransportWritable else { return .transportUnavailable }
        return sendPaste(text, toPane: identities.paneID(for: surfaceID))
    }

    /// tmux does the pasting, since it knows whether the pane's program asked
    /// for bracketed paste. Like typing, a paste returns the pane's viewport
    /// to the bottom.
    private func sendPaste(
        _ text: String,
        toPane paneID: TmuxPaneID?
    ) -> FocusedTerminalInputSubmissionResult {
        guard let paneID, let controller, let managed = managedSurfacesByPaneID[paneID] else {
            return .noFocusedSurface
        }
        guard !text.isEmpty else { return .empty }
        guard managed.rendererIsAvailable else { return .surfaceRejected }
        _ = controller.sendPaste(paneID: paneID, text) { _ in }
        managed.scrollViewportToBottom()
        return .accepted
    }

    /// Types `text` into the pane `surfaceID` shows, as the keyboard types into the focused one. Only
    /// panes of the window on screen have a surface that takes input.
    func sendInput(_ text: String, to surfaceID: UUID) -> FocusedTerminalInputSubmissionResult {
        guard isTransportWritable else { return .transportUnavailable }
        guard let managed = managedSurface(for: surfaceID) else { return .noFocusedSurface }
        return managed.sendInput(text)
    }

    func sendPasteAwaitingCommandCompletion(_ text: String, to surfaceID: UUID) async -> Bool {
        guard isTransportWritable,
              let managed = managedSurface(for: surfaceID)
        else { return false }
        return await managed.sendPasteAwaitingCommandCompletion(text)
    }

    func sendKeyEvent(
        _ event: GhosttySurfaceKeyEvent,
        to surfaceID: UUID
    ) -> FocusedTerminalInputSubmissionResult {
        guard isTransportWritable else { return .transportUnavailable }
        guard let managed = managedSurface(for: surfaceID) else { return .noFocusedSurface }
        return managed.sendKeyEvent(event)
    }

    func sendKeyEventAwaitingCommandCompletion(
        _ event: GhosttySurfaceKeyEvent,
        to surfaceID: UUID
    ) async -> Bool {
        guard isTransportWritable,
              let managed = managedSurface(for: surfaceID)
        else { return false }
        return await managed.sendKeyEventAwaitingCommandCompletion(event)
    }

    func sendKeyEventToFocusedSurface(_ event: GhosttySurfaceKeyEvent) -> FocusedTerminalInputSubmissionResult {
        if let preflight = preflightFocusedInput() { return preflight }
        return focusedManagedSurface?.sendKeyEvent(event) ?? .noFocusedSurface
    }

    func isMouseCaptured(for surfaceID: UUID) -> Bool {
        managedSurface(for: surfaceID)?.controlSurface.isMouseCaptured() ?? false
    }

    func sendMouseButton(
        to surfaceID: UUID,
        _ event: GhosttySurfaceMouseButtonEvent
    ) -> GhosttyMouseInputSubmissionOutcome {
        guard let managed = managedSurface(for: surfaceID) else {
            return .missingTarget(surfaceID)
        }
        return managed.sendMouseButton(event) ? .sent : .surfaceRejected
    }

    func sendMousePosition(
        to surfaceID: UUID,
        _ position: CGPoint,
        mods: GhosttySurfaceKeyEvent.Mods
    ) -> GhosttyMouseInputSubmissionOutcome {
        guard let managed = managedSurface(for: surfaceID) else {
            return .missingTarget(surfaceID)
        }
        managed.sendMousePosition(position, mods: mods)
        return .sent
    }

    func sendMouseScroll(
        to surfaceID: UUID,
        _ event: GhosttySurfaceMouseScrollEvent
    ) -> GhosttyMouseInputSubmissionOutcome {
        guard let managed = managedSurface(for: surfaceID) else {
            return .missingTarget(surfaceID)
        }
        managed.sendMouseScroll(event)
        return .sent
    }

    /// A tmux pane's history is in its local terminal, which reads the selection itself.
    func selectedText(in surfaceID: UUID, reportResult: Bool) async -> String? {
        managedSurface(for: surfaceID)?.controlSurface.readSelection()
    }

    /// A tmux pane's terminal knows where its lines wrap, so its link match is already whole.
    func completeLinkSelection(
        in surfaceID: UUID,
        at point: CGPoint,
        selected: GhosttyLongPressSelection
    ) async -> Bool {
        true
    }

    // MARK: tmux topology actions

    func reclaimActiveTmuxViewport() {
        controller?.reclaimActiveViewport()
    }

    func claimActiveTmuxViewportIfNeeded() {
        controller?.claimActiveViewportIfNeeded()
    }

    func refreshPaneMetadata(inTopLevel id: UUID) {
        guard let windowID = identities.windowID(for: id) else { return }
        controller?.requestRefreshWindowPaneMetadata(windowID: windowID)
        refreshPaneTitles()
    }

    /// Asks tmux for every pane's name in the session, for the breadcrumb and the menu's pane rows.
    /// Requests made while one is in flight coalesce into one more after it.
    func refreshPaneTitles() {
        guard !isRefreshingPaneTitles else {
            needsPaneTitlesRefresh = true
            return
        }
        let query: (@MainActor (String) async throws -> String)
        if let paneTitlesQuery {
            query = paneTitlesQuery
        } else if let controller {
            query = { try await controller.run($0) }
        } else {
            return
        }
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
                let apps = Self.parsePaneApps(reply)
                if apps != self.paneApps { self.paneApps = apps }
                let indexes = Self.parsePaneIndexes(reply)
                if indexes != self.paneIndexes { self.paneIndexes = indexes }
                let titles = Self.parsePaneTitles(reply)
                if titles != self.paneTitles { self.paneTitles = titles }
                let states = Self.parsePaneAgentStates(reply)
                if states != self.paneAgentStates { self.paneAgentStates = states }
            }
            if self.needsPaneTitlesRefresh {
                self.needsPaneTitlesRefresh = false
                self.refreshPaneTitles()
            }
        }
    }

    /// Asks each pane in the session for its id, agent state, app and title. The app is `appFormat`, else the
    /// pane's foreground command; a format with a single quote can't be quoted into the command, so it is
    /// ignored.
    nonisolated static func paneTitlesCommand(appFormat: String?) -> String {
        let app = TmuxPaneAppMonitor.format(appFormat)
        return "list-panes -s -F '#{pane_id} #{window_index} #{pane_index}\t#{@agent_active}\t\(app)\t#{pane_title}'"
    }

    nonisolated static let paneTitlesCommand = paneTitlesCommand(appFormat: nil)

    /// A pane's app read on its own, as the fallback poll does for the focused pane.
    func applyPolledApp(_ app: String, to paneID: TmuxPaneID) {
        guard paneApps[paneID] != app else { return }
        paneApps[paneID] = app
    }

    /// `%12 window pane<tab>agent state<tab>app<tab>name` lines from `paneTitlesCommand`; the two numbers may be
    /// missing, and the name may hold tabs.
    nonisolated private static func paneLines(
        _ reply: String
    ) -> [(TmuxPaneID, TmuxPaneIndex?, Substring, Substring, Substring)] {
        reply.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false)
            guard parts.count == 4 else { return nil }
            let head = parts[0].split(separator: " ")
            guard let first = head.first, first.hasPrefix("%"), let raw = UInt64(first.dropFirst()) else { return nil }
            let index = head.count == 3
                ? Int(head[1]).flatMap { window in Int(head[2]).map { TmuxPaneIndex(window: window, pane: $0) } }
                : nil
            return (TmuxPaneID(rawValue: raw), index, parts[1], parts[2], parts[3])
        }
    }

    /// The window and pane number of each pane the reply numbers.
    nonisolated static func parsePaneIndexes(_ reply: String) -> [TmuxPaneID: TmuxPaneIndex] {
        Dictionary(paneLines(reply).compactMap { id, index, _, _, _ in index.map { (id, $0) } }, uniquingKeysWith: { $1 })
    }

    nonisolated static func parsePaneTitles(_ reply: String) -> [TmuxPaneID: String] {
        Dictionary(paneLines(reply).map { ($0.0, String($0.4)) }, uniquingKeysWith: { $1 })
    }

    /// Panes whose app is not blank, lowercased and trimmed.
    nonisolated static func parsePaneApps(_ reply: String) -> [TmuxPaneID: String] {
        Dictionary(
            paneLines(reply).compactMap { id, _, _, app, _ in
                let value = app.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return value.isEmpty ? nil : (id, value)
            },
            uniquingKeysWith: { $1 }
        )
    }

    /// Panes whose agent state is set; a pane without an agent has none.
    nonisolated static func parsePaneAgentStates(_ reply: String) -> [TmuxPaneID: TerminalPaneAgentState] {
        Dictionary(
            paneLines(reply).compactMap { id, _, state, _, _ in TerminalPaneAgentState(tmuxValue: state).map { (id, $0) } },
            uniquingKeysWith: { $1 }
        )
    }

    func focusPane(_ id: UUID) -> GhosttyTerminalActionOutcome {
        guard let paneID = identities.paneID(for: id), let controller else {
            GhosttyRuntimeTrace.flowEventIfActive(
                GhosttyRuntimeTrace.paneSwitchFlow,
                event: "adapter.resolve.failed",
                fields: ["target_uuid": id.uuidString]
            )
            return .missingTarget(.pane(id))
        }
        GhosttyRuntimeTrace.flowEventIfActive(
            GhosttyRuntimeTrace.paneSwitchFlow,
            event: "adapter.resolve.ready",
            fields: [
                "pane": "\(paneID)",
                "target_uuid": id.uuidString,
            ]
        )
        if let topology = latestTopology,
           let activeWindowID = topology.activeWindowID,
           topology.panes.contains(where: {
               $0.id == paneID && $0.windowID == activeWindowID
           }),
           managedSurfacesByPaneID[paneID] != nil {
            // tmux reports no change for the pane it already has active, so a focus on it would never be confirmed
            // and would outlive the next pane tmux makes active.
            let isServerActive = topology.windows.first(where: { $0.id == activeWindowID })?.activePaneID == paneID
            pendingFocusedPaneID = isServerActive ? nil : paneID
            activeManagedPaneID = paneID
            activeManagedSurface = managedSurfacesByPaneID[paneID]
            objectWillChange.send()
        }
        session?.prepareForPaneSelection(paneID: paneID)
        controller.requestSelectPane(paneID: paneID)
        return .queued
    }

    func focusTopLevel(_ id: UUID) -> GhosttyTerminalActionOutcome {
        guard let windowID = identities.windowID(for: id), let controller else {
            return .missingTarget(.topLevel(id))
        }
        pendingFocusedPaneID = nil
        if let topology = latestTopology,
           let targetWindow = topology.windows.first(where: { $0.id == windowID }) {
            requestWindowSelection(targetWindow, in: topology, controller: controller)
        } else {
            controller.requestSelectWindow(windowID: windowID)
        }
        return .queued
    }

    func focusAdjacentTopLevel(
        _ direction: GhosttyRuntimeSelectionDirection
    ) -> GhosttyTerminalActionOutcome {
        guard
            let controller,
            let topology = latestTopology,
            !topology.windows.isEmpty,
            let activeWindowID = topology.activeWindowID,
            let activeIndex = topology.windows.firstIndex(where: { $0.id == activeWindowID })
        else {
            return .missingTarget(.adjacentTopLevel)
        }

        let targetIndex = direction.advancedIndex(
            from: activeIndex,
            count: topology.windows.count
        )
        guard targetIndex != activeIndex else {
            return .missingTarget(.adjacentTopLevel)
        }
        let targetWindow = topology.windows[targetIndex]
        requestWindowSelection(targetWindow, in: topology, controller: controller)
        return .queued
    }

    private func requestWindowSelection(
        _ targetWindow: TmuxSessionController.WindowInfo,
        in topology: TmuxSessionController.TopologySnapshot,
        controller: TmuxSessionController
    ) {
        pendingFocusedPaneID = nil
        if topology.activeWindowID != targetWindow.id,
           let targetPaneID = targetWindow.activePaneID {
            session?.prepareForPaneSelection(paneID: targetPaneID)
        }

        controller.requestSelectWindow(
            windowID: targetWindow.id,
            preferredPaneID: targetWindow.activePaneID
        )
    }

    func createTopLevel() -> GhosttyTerminalActionOutcome {
        guard let controller else { return .missingTarget(.host) }
        controller.requestNewWindow()
        return .queued
    }

    /// A new window called `name`, or tmux's automatic name when nil.
    @discardableResult
    func createTopLevel(named name: String?) -> GhosttyTerminalActionOutcome {
        guard let controller, controller.requestNewWindow(name: name) else { return .missingTarget(.host) }
        return .queued
    }

    func splitFocusedPane(
        _ direction: ghostty_action_split_direction_e
    ) -> GhosttyTerminalActionOutcome {
        guard let controller,
              let activeManagedPaneID,
              latestTopology?.panes.contains(where: { $0.id == activeManagedPaneID }) == true
        else {
            return .missingTarget(.focusedPane)
        }
        controller.requestSplit(
            paneID: activeManagedPaneID,
            direction: TmuxSessionController.SplitDirection(actionDirection: direction)
        )
        return .queued
    }

    func setFocusedPaneZoomed(_ zoomed: Bool) -> GhosttyTerminalActionOutcome {
        guard let controller,
              let activeManagedPaneID,
              let topology = latestTopology,
              let activeWindowID = topology.activeWindowID,
              topology.windows.contains(where: { $0.id == activeWindowID })
        else {
            return .missingTarget(.focusedPane)
        }
        controller.requestSetPaneZoomed(paneID: activeManagedPaneID, zoomed: zoomed)
        return .queued
    }

    func pinchZoom(_ zoomIn: Bool) -> GhosttyTerminalActionOutcome {
        guard let controller,
              let activeManagedPaneID,
              let topology = latestTopology,
              let activeWindowID = topology.activeWindowID,
              topology.panes.filter({ $0.windowID == activeWindowID }).count > 1
        else {
            return .missingTarget(.focusedPane)
        }
        controller.requestUserZoom(paneID: activeManagedPaneID, zoomed: zoomIn)
        return .queued
    }

    func resizePane(_ id: UUID, axis: GhosttyPaneResizeAxis, cells: UInt32) -> GhosttyTerminalActionOutcome {
        guard let paneID = identities.paneID(for: id), let controller else {
            return .missingTarget(.pane(id))
        }
        controller.requestResizePane(paneID: paneID, axis: axis, cells: cells)
        return .queued
    }

    func setZoomMultipaneWindowsByDefault(_ enabled: Bool) {
        controller?.setZoomMultipaneWindowsByDefault(enabled)
    }

    /// The "Predict typing" setting: GhosttyKit draws typed keys before their echo.
    func setPredictsTyping(_ enabled: Bool) {
        controller?.setPredictsTyping(enabled)
    }

    /// The session is ending: undo the zooms VoiceMux made. A runtime replaced by
    /// a new attempt skips this; the new attempt adopts them from their marks.
    func releaseZoomOwnership() {
        controller?.requestReleaseZoom()
    }

    func closePane(_ id: UUID) -> GhosttyTerminalActionOutcome {
        guard let paneID = identities.paneID(for: id), let controller else {
            return .missingTarget(.pane(id))
        }
        controller.requestClosePane(paneID: paneID)
        return .queued
    }

    func closeTopLevel(_ id: UUID) -> GhosttyTerminalActionOutcome {
        guard let windowID = identities.windowID(for: id), let controller else {
            return .missingTarget(.topLevel(id))
        }
        controller.requestCloseWindow(windowID: windowID)
        return .queued
    }

    /// The pane's index moves with it, so the titles query asks again for the menu's W:P numbers.
    func joinPane(_ id: UUID, beside target: UUID) -> GhosttyTerminalActionOutcome {
        guard let paneID = identities.paneID(for: id), let controller else {
            return .missingTarget(.pane(id))
        }
        guard let besidePaneID = identities.paneID(for: target) else {
            return .missingTarget(.pane(target))
        }
        controller.requestJoinPane(paneID: paneID, besidePaneID: besidePaneID)
        refreshPaneTitles()
        return .queued
    }


    /// Splits the window's active pane, as the menu's Split on a window that may not be the one on screen.
    func splitTopLevel(_ id: UUID, direction: ghostty_action_split_direction_e) -> GhosttyTerminalActionOutcome {
        guard let windowID = identities.windowID(for: id),
              let paneID = latestTopology?.windows.first(where: { $0.id == windowID })?.activePaneID,
              latestTopology?.panes.contains(where: { $0.id == paneID }) == true,
              let controller
        else {
            return .missingTarget(.topLevel(id))
        }
        controller.requestSplit(paneID: paneID, direction: TmuxSessionController.SplitDirection(actionDirection: direction))
        return .queued
    }

    func selectLayout(_ id: UUID, _ layout: TmuxSessionController.LayoutPreset) -> GhosttyTerminalActionOutcome {
        guard let windowID = identities.windowID(for: id), let controller else {
            return .missingTarget(.topLevel(id))
        }
        controller.requestSelectLayout(windowID: windowID, layout: layout)
        return .queued
    }

    /// The window's number changes, so the titles query, which reads each window's, asks again.
    func moveTopLevel(_ id: UUID, toIndex index: Int) -> GhosttyTerminalActionOutcome {
        guard let windowID = identities.windowID(for: id), let controller else {
            return .missingTarget(.topLevel(id))
        }
        controller.requestMoveWindow(windowID: windowID, toIndex: index)
        refreshPaneTitles()
        return .queued
    }

    /// Both windows' numbers change, so the titles query asks again.
    func swapTopLevels(_ id: UUID, with other: UUID) -> GhosttyTerminalActionOutcome {
        guard let windowID = identities.windowID(for: id), let controller else {
            return .missingTarget(.topLevel(id))
        }
        guard let otherWindowID = identities.windowID(for: other) else {
            return .missingTarget(.topLevel(other))
        }
        controller.requestSwapWindows(windowID: windowID, with: otherWindowID)
        refreshPaneTitles()
        return .queued
    }

    /// Renames a tmux window, from the menu's Rename or the agent's rename_window.
    func renameTopLevel(_ id: UUID, to name: String) -> Bool {
        guard let windowID = identities.windowID(for: id),
              latestTopology?.windows.contains(where: { $0.id == windowID }) == true,
              let controller
        else { return false }
        return controller.requestRenameWindow(windowID: windowID, name: name)
    }

    // MARK: The session

    /// Renames the session from the menu's Rename, and returns the name tmux read back: tmux turns `.` and `:` into `_`.
    func renameSession(to name: String) async -> String? {
        guard let controller else { return nil }
        do {
            return try await controller.renameSession(to: name)
        } catch {
            sessionActionFailed(error, event: "menu.renameSession.failed", label: "rename session")
            return nil
        }
    }

    /// How many other clients share this session, for the menu's Detach Others. The grid asks each time it opens,
    /// so a failure leaves Detach Others off without a notice, and is logged once for the session.
    func otherClientCount() async -> Int? {
        guard let controller else { return nil }
        do {
            return try await controller.otherClientNames().count
        } catch {
            if !hasLoggedOtherClientsFailure {
                hasLoggedOtherClientsFailure = true
                let nsError = error as NSError
                VoiceMuxLog.error(.tmux, "menu.otherClients.failed", ["domain": nsError.domain, "code": nsError.code])
            }
            return nil
        }
    }

    /// Detaches this session's other clients by name, one by one: `detach-client -a` would detach every client
    /// of the server, this phone's other sessions too.
    func detachOtherClients() async {
        guard let controller else { return }
        do {
            let names = try await controller.otherClientNames()
            if let error = await Self.detachEach(names, detach: { try await controller.detachClient(named: $0) }) {
                throw error
            }
        } catch {
            sessionActionFailed(error, event: "menu.detachOthers.failed", label: "detach clients")
        }
    }

    /// Detaches each of `names`, going on past one that fails, as a client can detach by itself between the list and
    /// its turn; the first failure, if any, to report once.
    static func detachEach(_ names: [String], detach: (String) async throws -> Void) async -> (any Error)? {
        var firstError: (any Error)?
        for name in names {
            do {
                try await detach(name)
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        return firstError
    }

    /// Kills the session on screen, from the menu's Close, by its id, which a rename doesn't change. True once it
    /// is gone, so its terminal closes; false, with a notice, while it lives on, so the terminal stays.
    func closeSession() async -> Bool {
        guard let controller else { return false }
        do {
            try await controller.killCurrentSession()
            return true
        } catch {
            guard !Self.sessionIsGone(after: error) else { return true }
            sessionActionFailed(error, event: "menu.closeSession.failed", label: "close session")
            return false
        }
    }

    /// Whether a kill that threw `error` killed the session all the same: tmux closes this client before it replies,
    /// which `run` reports as `.sessionUnavailable`.
    nonisolated static func sessionIsGone(after error: any Error) -> Bool {
        (error as? TmuxCommandError) == .sessionUnavailable
    }

    /// Logs a session action's failure by its error's domain and code alone, and tells the user.
    private func sessionActionFailed(_ error: any Error, event: StaticString, label: String) {
        let nsError = error as NSError
        VoiceMuxLog.error(.tmux, event, ["domain": nsError.domain, "code": nsError.code])
        commandFailure.presentFailure("tmux: \(label) failed")
    }

    /// Titles a tmux pane (`select-pane -T`), from the menu's Rename, and reads the titles again so the menu shows it.
    /// A name tmux would refuse, or a pane gone, sends nothing.
    func renamePane(_ id: UUID, to name: String) -> Bool {
        guard let paneID = identities.paneID(for: id),
              latestTopology?.panes.contains(where: { $0.id == paneID }) == true,
              let controller,
              controller.requestRenamePane(paneID: paneID, name: name)
        else { return false }
        refreshPaneTitles()
        return true
    }

    func enterFocusedTmuxCopyMode() -> GhosttyTerminalActionOutcome {
        guard let controller, let activeManagedPaneID else {
            return .missingTarget(.focusedPane)
        }
        controller.requestCopyMode(paneID: activeManagedPaneID)
        return .queued
    }

    // MARK: Prefix-table bindings

    /// Runs a binding's commands in order over the control channel, the first aimed at the focused pane
    /// (`TmuxBindingAction.targeted`). A command tmux refuses stops the rest, as in tmux, and is shown and logged by
    /// its error alone.
    func runTmuxBindingCommands(_ commands: [String]) -> GhosttyTerminalActionOutcome {
        guard let controller else { return .missingTarget(.focusedPane) }
        let aimed = TmuxBindingAction.targeted(commands, at: activeManagedPaneID)
        Task { @MainActor [weak self] in
            for command in aimed {
                do {
                    _ = try await controller.run(command)
                } catch {
                    guard !(error is CancellationError) else { return }
                    VoiceMuxLog.error(.tmux, "tmuxKeys.bindingFailed", ["commands": aimed.count], error: error)
                    self?.commandFailure.presentFailure("tmux: that key's command failed")
                    return
                }
            }
        }
        return .queued
    }

    func presentTmuxBindingRefusal(_ message: String) {
        commandFailure.presentFailure(message)
    }

    /// `resize-pane -Z`: zooms the focused pane in, or its window out when it is zoomed.
    func toggleFocusedPaneZoom() -> GhosttyTerminalActionOutcome {
        let zoomed = latestTopology.flatMap { topology in
            topology.windows.first { $0.id == topology.activeWindowID }?.zoomed
        } ?? false
        return setFocusedPaneZoomed(!zoomed)
    }

    /// The focused pane and its window, with the confirmation the menu shows before closing it.
    func focusedPaneCloseRequest() -> GhosttyBindingCloseRequest? {
        guard let paneSurface = activeManagedSurface?.id,
              let windowSurface = topologySnapshot.selectedTopLevelID
        else { return nil }
        let pane = paneSelectionSheetRenderProjection(topLevelID: windowSurface).panes.first { $0.id == paneSurface }
        guard let confirmation = pane?.closeConfirmation else { return nil }
        return GhosttyBindingCloseRequest(target: .pane(paneSurface, topLevelID: windowSurface), confirmation: confirmation)
    }

    /// The window on screen, with the confirmation the menu shows before closing it.
    func focusedWindowCloseRequest() -> GhosttyBindingCloseRequest? {
        guard let windowSurface = topologySnapshot.selectedTopLevelID,
              let confirmation = windowSelectionSheetRenderProjection().windows
                  .first(where: { $0.id == windowSurface })?.closeConfirmation
        else { return nil }
        return GhosttyBindingCloseRequest(target: .topLevel(windowSurface), confirmation: confirmation)
    }

    // MARK: Selection sheet projections

    func createTopLevelInteractionEffect() -> GhosttyTopologyActionInteractionEffect {
        GhosttyTerminalPresentationProjector.createTopLevelInteractionEffect()
    }

    func splitFocusedPaneInteractionEffect() -> GhosttyTopologyActionInteractionEffect {
        GhosttyTerminalPresentationProjector.splitFocusedPaneInteractionEffect()
    }

    func splitTopLevelInteractionEffect(_ id: UUID) -> GhosttyTopologyActionInteractionEffect {
        GhosttyTerminalPresentationProjector.splitTopLevelInteractionEffect(id, snapshot: topologySnapshot)
    }

    func closeTopLevelInteractionEffect(_ id: UUID) -> GhosttyTopologyActionInteractionEffect {
        GhosttyTerminalPresentationProjector.closeTopLevelInteractionEffect(
            id,
            snapshot: topologySnapshot
        )
    }

    func closePaneInteractionEffect(
        _ id: UUID,
        inTopLevel topLevelID: UUID
    ) -> GhosttyTopologyActionInteractionEffect {
        GhosttyTerminalPresentationProjector.closePaneInteractionEffect(
            id,
            inTopLevel: topLevelID,
            snapshot: topologySnapshot
        )
    }

    func paneCount(topLevelID: UUID) -> Int {
        GhosttyTerminalPresentationProjector.paneCount(
            topLevelID: topLevelID,
            snapshot: topologySnapshot
        )
    }

    var topLevelNoun: GhosttyTopLevelNoun { .window }
    var supportsPaneOverview: Bool { true }

    /// The windows, each asking before it closes with its panes.
    func windowSelectionSheetRenderProjection() -> GhosttyWindowSelectionSheetRenderProjection {
        let projection = GhosttyTerminalPresentationProjector.windowSelectionSheetRenderProjection(
            snapshot: topologySnapshot
        )
        let leaves = Dictionary(
            uniqueKeysWithValues: topologySnapshot.topLevels.map { ($0.id, $0.leafIDs) }
        )
        return GhosttyWindowSelectionSheetRenderProjection(
            windows: projection.windows.map { window in
                var window = window
                // Any of its panes knows the window's number.
                window.tmuxIndex = (leaves[window.id] ?? []).lazy
                    .compactMap { self.identities.paneID(for: $0).flatMap { self.paneIndexes[$0] } }.first?.window
                let number = window.tmuxIndex ?? window.displayIndex
                let panes = window.paneCount == 1 ? "1 pane" : "\(window.paneCount) panes"
                window.closeConfirmation = GhosttyCloseConfirmation(
                    title: "Close Window?",
                    message: "This will close Window \(number) and \(panes).",
                    action: "Close Window \(number)"
                )
                window.renameField = TerminalRenameField(name: window.displayName, placeholder: "Window name")
                return window
            },
            selectedWindowID: projection.selectedWindowID,
            previewLeafIDs: capturablePreviewLeafIDs(projection.previewLeafIDs)
        )
    }

    private func capturablePreviewLeafIDs(_ prioritizedLeafIDs: [UUID]) -> [UUID] {
        guard let session else { return [] }
        return prioritizedLeafIDs.filter { leafID in
            guard let paneID = identities.paneID(for: leafID) else { return false }
            return session.surfacesByPaneID[paneID] != nil
        }
    }

    /// The window's panes, each asking before it closes.
    func paneSelectionSheetRenderProjection(
        topLevelID: UUID
    ) -> GhosttyPaneSelectionSheetRenderProjection {
        let selectedTopLevelID = topologySnapshot.selectedTopLevelID
        let untitled = GhosttyTerminalPresentationProjector.paneSelectionSheetRenderProjection(
            topLevelID: topLevelID,
            snapshot: topologySnapshot,
            viewport: selectedTopLevelID == topLevelID
                ? terminalViewportPresentationProjection
                : nil
        )
        let titled = untitled.panes.map { pane in
            let paneID = identities.paneID(for: pane.id)
            // Another window's panes have no viewport, so take what they run and where from tmux's own list, or
            // they show as "Pane 1" there and as "bash" once their window is current.
            let info = paneID.flatMap { id in latestTopology?.panes.first { $0.id == id } }
            var pane = GhosttyPaneSelectionSheetRenderProjection.Pane(
                id: pane.id,
                frame: pane.frame,
                currentCommand: pane.currentCommand.isEmpty ? info?.currentCommand ?? "" : pane.currentCommand,
                currentPath: pane.currentPath.isEmpty ? info?.currentPath ?? "" : pane.currentPath,
                closeConfirmation: nil,
                renameField: pane.renameField
            )
            pane.title = paneID.flatMap { paneTitles[$0] }
            pane.renameField = TerminalRenameField(name: pane.title ?? "", placeholder: "Pane name")
            pane.tmuxIndex = paneID.flatMap { paneIndexes[$0]?.pane }
            pane.agentState = paneID.flatMap { paneAgentStates[$0] }
            return pane
        }
        let lone = titled.count == 1
        return GhosttyPaneSelectionSheetRenderProjection(
            panes: titled.map { pane in
                var pane = pane
                pane.closeConfirmation = Self.paneCloseConfirmation(isOnlyPane: lone)
                return pane
            },
            selectedPaneID: untitled.selectedPaneID,
            isServerZoomed: untitled.isServerZoomed
        )
    }

    private static func paneCloseConfirmation(isOnlyPane: Bool) -> GhosttyCloseConfirmation {
        GhosttyCloseConfirmation(
            title: "Close this pane?",
            message: isOnlyPane
                ? "Anything running in it stops. This is the only pane in the window, so closing it can close the window too."
                : "Anything running in it stops.",
            action: "Close Pane"
        )
    }
}

// MARK: - Shared reason mapping

extension TmuxSessionController.DetachReason {
    var terminalDisconnectReason: TerminalDisconnectReason {
        switch self {
        // tmux ends the client whether the session ended or another client detached this one; reconnecting
        // attaches if the session is still there and finds out if it isn't.
        case .serverExited(let reason):
            TerminalDisconnectReason(kind: .transportIO, message: reason ?? "tmux ended the client")
        case .transportClosed:
            TerminalDisconnectReason(
                kind: .transportIO,
                message: "connection lost"
            )
        case .keepaliveTimeout:
            TerminalDisconnectReason(
                kind: .transportIO,
                message: "the server stopped answering",
                closedByKeepalive: true
            )
        case .pathChanged:
            TerminalDisconnectReason(
                kind: .transportIO,
                message: "the network changed and the server stopped answering",
                closedForPathChange: true
            )
        case .channelAborted:
            TerminalDisconnectReason(
                kind: .runtime,
                message: "tmux control protocol error"
            )
        case .outOfMemory:
            TerminalDisconnectReason(
                kind: .runtime,
                message: "tmux session sync failed"
            )
        case .sessionEnded:
            TerminalDisconnectReason(kind: .sessionEnded, message: "tmux has no session by this name")
        }
    }
}

extension TmuxSessionController.CloseReason {
    var terminalDisconnectReason: TerminalDisconnectReason {
        switch self {
        case .unsupportedVersion(let version):
            BackendProblem.unsupportedVersion(version).disconnectReason(for: .tmux)
        }
    }
}

private extension TmuxSessionController.SplitDirection {
    init(actionDirection: ghostty_action_split_direction_e) {
        switch actionDirection {
        case GHOSTTY_SPLIT_DIRECTION_LEFT: self = .left
        case GHOSTTY_SPLIT_DIRECTION_UP: self = .up
        case GHOSTTY_SPLIT_DIRECTION_DOWN: self = .down
        default: self = .right
        }
    }
}

// MARK: Agent highlights

extension TmuxTerminalScreenAdapter {
    /// A pane on screen by its surface; a pane or window elsewhere in the session as `.otherWindow`.
    func agentHighlightRegion(for target: AgentApprovalTarget) -> AgentHighlightRegion? {
        guard let topology = latestTopology else { return nil }
        switch target {
        case .pane(let id):
            guard let raw = Self.agentID(id, prefix: "%"),
                  let pane = topology.panes.first(where: { $0.id == TmuxPaneID(raw) })
            else { return nil }
            if pane.windowID == topology.activeWindowID, let surface = surfaceID(forPane: pane.id),
               terminalViewportPresentationProjection.panes.contains(where: { $0.id == surface && $0.visibleFrame != nil }) {
                return .pane(surface)
            }
            return .otherWindow
        case .window(let id):
            guard let raw = Self.agentID(id, prefix: "@"),
                  topology.windows.contains(where: { $0.id == TmuxWindowID(raw) })
            else { return nil }
            return TmuxWindowID(raw) == topology.activeWindowID ? .shownWindow : .otherWindow
        }
    }

    /// The number in an agent's `%3` or `@3`.
    private static func agentID(_ id: String, prefix: Character) -> UInt64? {
        guard id.first == prefix else { return nil }
        return UInt64(id.dropFirst())
    }
}
