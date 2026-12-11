import Combine
import Foundation
import SwiftUI

enum SSHPublicKeyInstallDraftError: Error, Equatable, LocalizedError {
    case invalidHost
    case invalidPort
    case invalidUsername
    case invalidPrivateKey

    var errorDescription: String? {
        switch self {
        case .invalidHost:
            "IP or hostname is required."
        case .invalidPort:
            "Port must be a number from 1 to 65535."
        case .invalidUsername:
            "Username is required."
        case .invalidPrivateKey:
            "Import a valid OpenSSH private key."
        }
    }
}

struct ActiveTerminalSession: Identifiable, Equatable, Sendable {
    let id: SavedWorkspace.ID
    var target: SessionTarget
    var instanceID: UUID
    var runtimeState: TerminalRuntimeState
    var automaticReconnectAttemptedSources: Set<TerminalReconnectSource>

    init(
        target: SessionTarget,
        instanceID: UUID = UUID(),
        runtimeState: TerminalRuntimeState = .connecting,
        automaticReconnectAttemptedSources: Set<TerminalReconnectSource> = []
    ) {
        self.id = target.workspace.id
        self.target = target
        self.instanceID = instanceID
        self.runtimeState = runtimeState
        self.automaticReconnectAttemptedSources = automaticReconnectAttemptedSources
    }

    mutating func replaceRuntime(source: TerminalReconnectSource) {
        instanceID = UUID()
        target.opening = source == .restart ? .create : .attach
        reconnectRuntime(source: source)
    }

    /// A reconnect that keeps the runtime, which opens a new connection itself.
    mutating func reconnectRuntime(source: TerminalReconnectSource) {
        runtimeState = .reconnecting(source)
        if !source.isAutomatic {
            automaticReconnectAttemptedSources.removeAll()
        }
    }

    mutating func applyRuntimeState(_ state: TerminalRuntimeState) {
        runtimeState = state
        if TerminalRuntimeStateProjection.isRootVisibleConnected(state) {
            automaticReconnectAttemptedSources.removeAll()
        }
    }

    /// A return to the foreground earns a new foreground retry, whatever the last one did.
    mutating func allowForegroundReconnect() {
        automaticReconnectAttemptedSources.remove(.foreground)
    }

    mutating func markAutomaticReconnectAttempted(source: TerminalReconnectSource) -> Bool {
        guard source.isAutomatic else { return true }
        return automaticReconnectAttemptedSources.insert(source).inserted
    }
}

struct TerminalRuntimeAttemptKey: Hashable, Sendable {
    let workspaceID: SavedWorkspace.ID
    let instanceID: UUID

    init(workspaceID: SavedWorkspace.ID, instanceID: UUID) {
        self.workspaceID = workspaceID
        self.instanceID = instanceID
    }

    init(session: ActiveTerminalSession) {
        self.init(workspaceID: session.id, instanceID: session.instanceID)
    }
}

/// Why a runtime attempt stops. Ending the session undoes what VoiceMux left on
/// the server (its zooms); a replacement leaves it for the new attempt, which
/// adopts it from tmux's marks on the server.
enum TerminalRuntimeStopReason: Equatable, Sendable {
    case sessionEnded
    case replacedByNewAttempt
}

/// The screen model behind one active session. The root speaks to it
/// through these operations; the view builds the shared screen over the model's adapter.
@MainActor
enum TerminalRuntime {
    case tmux(TmuxScreenModel)

    var target: SessionTarget {
        switch self {
        case .tmux(let model): model.target
        }
    }

    /// True when no connection is open or opening, so the root may replace the model.
    var isDisconnected: Bool {
        switch self {
        case .tmux(let model): model.isDisconnected
        }
    }

    /// Where a preview's file is on the server: an absolute path as printed, a relative one in the current
    /// directory of the pane it was printed in, which tmux reports when asked.
    func terminalPreviewPathResolver(
        for candidate: TerminalPreviewCandidate,
        from surfaceID: UUID
    ) -> TerminalPreviewSession.PathResolver {
        switch candidate.target {
        case .localhost, .web:
            // Live targets and web addresses carry their destination; the session never invokes this resolver
            // for them.
            return { "" }
        case .file(.absolute(let remotePath)):
            return { remotePath }
        case .file(.home):
            // The preview session resolves a `~/` path against the server's home; it never invokes this.
            return { "" }
        case .file(.relative(let path)):
            let relativePath = TerminalPreviewPath.relative(path)
            let currentDirectory = switch self {
            case .tmux(let model): model.paneCurrentDirectory(from: surfaceID)
            }
            return { try relativePath.resolved(relativeTo: try await currentDirectory()) }
        }
    }

    func handleAppLifecyclePhase(_ phase: GhosttyAppLifecyclePhase) {
        switch self {
        case .tmux(let model): model.handleAppLifecyclePhase(phase)
        }
    }

    func applyTerminalSettings(_ settings: TerminalSettings) throws {
        switch self {
        case .tmux(let model): try model.applyTerminalSettings(settings)
        }
    }

    /// The font size the terminal draws at now, where a pinch to resize text starts.
    var drawnTerminalFontSize: Float32? {
        switch self {
        case .tmux(let model): model.drawnTerminalFontSize
        }
    }

    /// Draws the terminal at a pinch's font size while it goes on (nil: at its settings again), with no resize.
    func previewTerminalFontSize(_ fontSize: Float32?) throws {
        switch self {
        case .tmux(let model): try model.previewTerminalFontSize(fontSize)
        }
    }

    /// Follows the server's tmux config switch: off, its `@voicemux-*` options are neither read nor watched; on,
    /// they are read at once if the session is attached.
    func setUsesTmuxConfig(_ isOn: Bool) {
        switch self {
        case .tmux(let model): model.setUsesTmuxConfig(isOn)
        }
    }

    /// Follows the server's config for the session's panes' apps (`@voicemux-app-format` and its profiles).
    func applyPaneAppConfig(_ config: TmuxVoiceMuxConfig?) {
        switch self {
        case .tmux(let model): model.applyPaneAppConfig(config)
        }
    }

    /// Whether the root shows this session; only a shown session draws. A tmux session stays attached
    /// either way, and its screen claims the viewport once selected.
    func setSelected(_ selected: Bool) {
        switch self {
        case .tmux(let model): model.setSelected(selected)
        }
    }

    func stop(_ reason: TerminalRuntimeStopReason) async {
        switch self {
        case .tmux(let model): await model.stop(reason)
        }
    }

    /// Ends the connection but keeps the terminal on screen for a reconnect; nil when there is nothing to keep.
    func keepScreenForReconnect() -> GhosttyKeptTerminal? {
        switch self {
        case .tmux(let model): model.keepScreenForReconnect()
        }
    }

    /// Opens the panes where the kept terminal of the reconnect this runtime replaces had them scrolled. True
    /// while some pane's rows are still to come; `whenSettled` says when they have come, or stopped coming.
    func restoreScrollPositions(
        _ positions: [AnyHashable: GhosttyKeptScrollAnchor],
        whenSettled: @escaping (GhosttyManagedSurface.AnchorSettlement) -> Void
    ) -> Bool {
        switch self {
        case .tmux(let model): model.restoreScrollPositions(positions, whenSettled: whenSettled)
        }
    }

    /// Calls `fitted` once the window on screen is at this client's width and drawn there, and returns why it
    /// isn't yet; nil, calling nothing, when it is now.
    func whenFitted(_ fitted: @escaping () -> Void) -> TmuxScreenFit? {
        switch self {
        case .tmux(let model): model.whenFitted(fitted)
        }
    }
}

struct ActiveTerminalScreenEntry: Identifiable {
    let id: SavedWorkspace.ID
    let instanceID: UUID
    let runtimeAttemptKey: TerminalRuntimeAttemptKey
    let presentation: GhosttySurfaceScreenPresentation
    /// The session's effective settings as they are now; the runtime's own target keeps those it was made with.
    let terminalSettings: TerminalSettings
    let runtime: TerminalRuntime
    let reconnectCarryover: GhosttyReconnectCarryover
    let attachmentTransferServiceFactory: @Sendable () -> any GhosttyAttachmentTransferService
    let terminalPreviewClientFactory: @Sendable () -> TerminalPreviewClient?
    let shellHistory: ShellHistorySource?

    init(
        session: ActiveTerminalSession,
        toolbarItems: [InputSurfaceItem],
        composerItems: [InputSurfaceItem],
        tmuxConfig: TmuxSessionConfig?,
        runtime: TerminalRuntime,
        reconnectCarryover: GhosttyReconnectCarryover,
        attachmentTransferServiceFactory: @escaping @Sendable () -> any GhosttyAttachmentTransferService,
        terminalPreviewClientFactory: @escaping @Sendable () -> TerminalPreviewClient?,
        shellHistory: ShellHistorySource? = nil
    ) {
        self.shellHistory = shellHistory
        self.id = session.id
        self.instanceID = session.instanceID
        self.runtimeAttemptKey = TerminalRuntimeAttemptKey(session: session)
        self.presentation = GhosttySurfaceScreenPresentation(
            workspaceID: session.target.workspace.id,
            sessionName: session.target.workspace.sessionName,
            serverName: session.target.server.displayName,
            terminalTheme: session.target.terminalSettings.theme,
            toolbarItems: toolbarItems,
            composerItems: composerItems,
            tmuxConfig: tmuxConfig,
            loadingTitle: TerminalRuntimeStatusPresentation.projection(
                for: session.runtimeState
            ).loadingTitle ?? TerminalRuntimeStatusPresentation.defaultLoadingTitle,
            runtimeState: session.runtimeState,
            terminalWidthFactor: session.target.terminalSettings.terminalWidthFactor,
            pinchResizesText: session.target.terminalSettings.pinchResizesText
        )
        self.terminalSettings = session.target.terminalSettings
        self.runtime = runtime
        self.reconnectCarryover = reconnectCarryover
        self.attachmentTransferServiceFactory = attachmentTransferServiceFactory
        self.terminalPreviewClientFactory = terminalPreviewClientFactory
    }
}

/// One backend's discovery on one server.
struct SessionDiscoveryState: Equatable {
    enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed
    }

    static let idle = SessionDiscoveryState(
        phase: .idle,
        lastSuccessfulSessions: nil,
        hostKeyChallenge: nil,
        problem: nil,
        executablePath: nil
    )

    let phase: Phase
    let lastSuccessfulSessions: [DiscoveredSession]?
    let hostKeyChallenge: SSHHostKeyTrustChallenge?
    /// Why the last refresh failed, when it was the backend's program on the server.
    let problem: BackendProblem?
    /// Where the last refresh found the backend's program, when it listed its sessions.
    let executablePath: String?
    /// Why the last refresh failed, when it wasn't the backend's program or the host key.
    var failure: ServerCheckFailure? = nil
    /// The backend's first refresh runs and, for at most `VoiceMuxRootModel.firstSessionListWait`, its saved
    /// sessions wait for it (`SessionReconciliation.includesSavedWorkspace`).
    var withholdsSavedSessions = false

    var sessions: [DiscoveredSession] {
        lastSuccessfulSessions ?? []
    }

    var sessionNames: [String] {
        sessions.map(\.name)
    }

    var isLoading: Bool {
        phase == .loading
    }

    func startingRefresh() -> Self {
        Self(
            phase: .loading,
            lastSuccessfulSessions: lastSuccessfulSessions,
            hostKeyChallenge: nil,
            problem: nil,
            executablePath: nil,
            withholdsSavedSessions: lastSuccessfulSessions == nil
        )
    }

    /// The first refresh took longer than its saved sessions wait: they show while it runs.
    func releasingSavedSessions() -> Self {
        var state = self
        state.withholdsSavedSessions = false
        return state
    }

    func finishingRefresh(with listing: SessionListing) -> Self {
        Self(
            phase: .loaded,
            lastSuccessfulSessions: listing.sessions,
            hostKeyChallenge: nil,
            problem: nil,
            executablePath: listing.executablePath
        )
    }

    func failingRefresh(
        hostKeyChallenge: SSHHostKeyTrustChallenge? = nil,
        problem: BackendProblem? = nil,
        failure: ServerCheckFailure = .other
    ) -> Self {
        Self(
            phase: .failed,
            lastSuccessfulSessions: lastSuccessfulSessions,
            hostKeyChallenge: hostKeyChallenge,
            problem: problem,
            executablePath: nil,
            failure: hostKeyChallenge == nil && problem == nil ? failure : nil
        )
    }

    func cancellingRefresh() -> Self {
        guard let lastSuccessfulSessions else { return .idle }
        return Self(
            phase: .loaded,
            lastSuccessfulSessions: lastSuccessfulSessions,
            hostKeyChallenge: nil,
            problem: nil,
            executablePath: nil
        )
    }

    /// A session that just opened exists and runs, whatever the last list said.
    func confirmingExistingSession(named sessionName: String) -> Self {
        guard var lastSuccessfulSessions else { return self }
        let running = DiscoveredSession(name: sessionName, isRunning: true)
        if let index = lastSuccessfulSessions.firstIndex(where: { $0.name == sessionName }) {
            guard !lastSuccessfulSessions[index].isRunning else { return self }
            lastSuccessfulSessions[index] = running
        } else {
            lastSuccessfulSessions.append(running)
        }
        return Self(
            phase: phase,
            lastSuccessfulSessions: lastSuccessfulSessions,
            hostKeyChallenge: hostKeyChallenge,
            problem: problem,
            executablePath: executablePath,
            failure: failure
        )
    }
}

/// A server id that isn't in the library, as when it was deleted meanwhile.
enum SavedServerLookupError: Error, Equatable {
    case notFound
}

/// Why a server's sessions couldn't be listed, for a reason that isn't tmux's or the host key's.
enum ServerCheckFailure: Equatable, Sendable {
    /// Nothing answered at the server's address.
    case unreachable
    /// Nothing answered, and the phone has no usable network.
    case offline
    /// The server turned the saved credentials down.
    case authentication
    /// The connection failed some other way.
    case other

    init(_ error: any Error) {
        switch GhosttyTerminalDisconnectReasonClassifier.transportStartFailure(error).kind {
        case .serverUnreachable: self = .unreachable
        case .authentication: self = .authentication
        default: self = .other
        }
    }

    /// Unreachable reads as offline when the phone has no usable network.
    func markingOffline(isNetworkUsable: Bool) -> Self {
        self == .unreachable && !isNetworkUsable ? .offline : self
    }
}

/// Discovery on one server.
struct ServerSessionDiscovery: Equatable {
    static let idle = ServerSessionDiscovery(tmux: .idle)

    var tmux: SessionDiscoveryState

    subscript(backend: SessionBackend) -> SessionDiscoveryState {
        get {
            switch backend {
            case .tmux: tmux
            }
        }
        set {
            switch backend {
            case .tmux: tmux = newValue
            }
        }
    }

    var hostKeyChallenge: SSHHostKeyTrustChallenge? {
        tmux.hostKeyChallenge
    }

    var isLoading: Bool {
        tmux.isLoading
    }

    var isIdle: Bool {
        tmux.phase == .idle
    }

    /// Whether the server's sessions haven't been listed: discovery hasn't run, or a cancelled refresh ended
    /// before its result.
    var hasIdleBackend: Bool {
        tmux.phase == .idle
    }

    func mapping(_ transform: (SessionDiscoveryState) -> SessionDiscoveryState) -> Self {
        Self(tmux: transform(tmux))
    }

    var notices: ServerDiscoveryNotices {
        if let hostKeyChallenge {
            return ServerDiscoveryNotices(hostKey: hostKeyChallenge, checkFailed: false, backendProblems: [:])
        }
        let checkFailed = tmux.phase == .failed && tmux.problem == nil
        var backendProblems: [SessionBackend: BackendProblem] = [:]
        if tmux.phase == .failed {
            backendProblems[.tmux] = tmux.problem
        }
        return ServerDiscoveryNotices(
            hostKey: nil,
            checkFailed: checkFailed,
            backendProblems: backendProblems,
            checkFailure: checkFailed ? tmux.failure ?? .other : nil
        )
    }
}

/// What a server's discovery has to say, each where it applies: a host key to review at the top of the
/// server page, a server that couldn't be checked after its saved sessions, and a backend's own problem on
/// that backend's saved sessions and where its path is set. A backend missing from a server where none of its
/// sessions is saved shows nowhere on the server page: most servers have only one of the two.
struct ServerDiscoveryNotices: Equatable {
    static let none = ServerDiscoveryNotices(hostKey: nil, checkFailed: false, backendProblems: [:])

    /// Nothing on the server can be checked until it's reviewed.
    let hostKey: SSHHostKeyTrustChallenge?
    /// Neither backend could be checked, for a reason that isn't either backend's: the server didn't answer,
    /// signing in failed, or the connection dropped.
    let checkFailed: Bool
    let backendProblems: [SessionBackend: BackendProblem]
    /// Why the server couldn't be checked, when `checkFailed`.
    var checkFailure: ServerCheckFailure? = nil

    /// Nothing that can run was found for either backend, on Automatic or at the path set.
    var isNeitherBackendInstalled: Bool {
        backendProblems[.tmux]?.isNotFound == true
    }

    /// No session on the server could be listed.
    var isServerUnchecked: Bool {
        hostKey != nil || checkFailed
    }

    /// Whether the server page shows a backend's problem: on that backend's saved sessions, or as one line when
    /// neither backend is installed.
    func showsBackendProblem(savedBackends: Set<SessionBackend>) -> Bool {
        isNeitherBackendInstalled || backendProblems.keys.contains(where: savedBackends.contains)
    }
}

enum SessionReconciliation {
    /// Hides a saved session once its backend's discovery succeeds without listing it, and while the backend's
    /// first discovery runs, for up to `VoiceMuxRootModel.firstSessionListWait`: until then nothing says the
    /// session still exists, and one tmux lost (to a crash, or killed from elsewhere) would show, and count on its
    /// server's row, only to drop out when the list came. A backend whose discovery hasn't run, failed, or is slower
    /// than that shows them all, to try. Each backend's discovery says nothing about the other's sessions.
    static func includesSavedWorkspace(
        _ workspace: SavedWorkspace,
        discoveries: [SavedServer.ID: ServerSessionDiscovery]
    ) -> Bool {
        guard let discovery = discoveries[workspace.serverID]?[workspace.backend] else { return true }
        guard let sessions = discovery.lastSuccessfulSessions else { return !discovery.withholdsSavedSessions }
        return sessions.contains { $0.name == workspace.sessionName }
    }

    /// Whether `serverID`'s first list of sessions is out and its saved sessions wait for it
    /// (`includesSavedWorkspace`): how many sessions it has isn't known yet, so its row shows no count.
    static func awaitsFirstList(
        on serverID: SavedServer.ID,
        discoveries: [SavedServer.ID: ServerSessionDiscovery]
    ) -> Bool {
        guard let discovery = discoveries[serverID] else { return false }
        return discovery.tmux.lastSuccessfulSessions == nil && discovery.tmux.withholdsSavedSessions
    }
}

@MainActor
@Observable
final class VoiceMuxRootModel {
    private struct SessionRefresh {
        let id: UUID
        let task: Task<Void, Never>
    }

    private static let libraryPrewarmServerLimit = 3

    private struct EditServerTrustSnapshot {
        let setupID: UUID
        let serverID: SavedServer.ID
        let identity: TrustedHostIdentity?
    }

    private struct SetupAction: Equatable {
        let id: UUID
        let setupID: UUID
    }

    typealias TerminalScreenModelFactory = @MainActor @Sendable (
        SessionTarget,
        UUID,
        @escaping TmuxScreenModel.TransportFactory,
        @escaping (TerminalRuntimeStateUpdate) -> Void,
        TmuxSessionController.ClientSize?,
        TmuxSessionController?
    ) -> TmuxScreenModel

    enum SetupMode: Equatable {
        case newServer
        case newWorkspace(SavedServer.ID)
        /// Fixing a server's sign-in, then connecting to the saved session `reconnectWorkspaceID`, or to
        /// `unsavedReconnect`, a session discovery found that isn't saved (and isn't saved by this either).
        case editServer(
            SavedServer.ID,
            reconnectWorkspaceID: SavedWorkspace.ID?,
            unsavedReconnect: SavedWorkspace? = nil
        )
        case editWorkspace(SavedServer.ID, SavedWorkspace.ID)

        var existingServerID: SavedServer.ID? {
            switch self {
            case .newServer:
                nil
            case .newWorkspace(let serverID), .editServer(let serverID, _, _), .editWorkspace(let serverID, _):
                serverID
            }
        }

        var existingWorkspaceID: SavedWorkspace.ID? {
            switch self {
            case .newServer, .newWorkspace, .editServer:
                nil
            case .editWorkspace(_, let workspaceID):
                workspaceID
            }
        }
    }

    struct ConnectionSetupState: Equatable {
        enum SubmissionIssue: Equatable {
            case hostKeyTrustRequired(SSHHostKeyTrustChallenge)
            case verificationFailed(String)
            case saveFailed
        }

        var draft: TmuxConnectionDraft
        var validation: TmuxConnectionDraftValidation
        var submissionIssue: SubmissionIssue?
        let mode: SetupMode
        /// The draft as the setup began.
        let initialDraft: TmuxConnectionDraft

        init(
            draft: TmuxConnectionDraft,
            validation: TmuxConnectionDraftValidation = .empty,
            submissionIssue: SubmissionIssue? = nil,
            mode: SetupMode
        ) {
            self.draft = draft
            self.validation = validation
            self.submissionIssue = submissionIssue
            self.mode = mode
            self.initialDraft = draft
        }

        /// Whether closing the setup would throw away something entered since it began.
        var hasChanges: Bool { draft != initialDraft }
    }

    enum State: Equatable {
        case loading
        case library
        case terminal(SavedWorkspace.ID)
        case failed(String)
    }

    private(set) var state: State = .loading {
        didSet {
            reconcileRuntimeSelection()
            refreshAgentContext()
            refreshComposerDraftPane()
            followOnScreenTerminalSettings()
            rememberShownServer()
            if case .terminal(let id) = state, oldValue != state {
                offerHeldInputIfSelected(id)
            }
        }
    }
    private(set) var connectionSetup: ConnectionSetupState?
    /// The open setup is the setup wizard's, which shows its own fields.
    private(set) var isConnectionSetupInWizard = false
    private(set) var library: ConnectionLibrarySnapshot = .empty
    /// This device's settings layer: its overrides (`overriddenKeys`) and the device-only settings. What a
    /// session uses is `effectiveTerminalSettings(serverID:)`, which adds the server's tmux options.
    private(set) var terminalSettings: TerminalSettings = .default {
        didSet {
            if terminalSettings.shellHistoryLimit != oldValue.shellHistoryLimit {
                for cache in shellHistoryCaches.values { cache.historyLimit = terminalSettings.shellHistoryLimit }
            }
            // Imported fonts register when settings load, before any terminal writes its Ghostty config.
            if terminalSettings.importedFonts != oldValue.importedFonts {
                // Fonts whose file is gone (or no longer registers) leave the list and the selection.
                let registered = CustomFontStore.shared.registerAll(terminalSettings.importedFonts)
                if registered != terminalSettings.importedFonts {
                    var pruned = terminalSettings
                    pruned.importedFonts = registered
                    if let font = pruned.font, !registered.contains(font) { pruned.font = nil }
                    terminalSettings = pruned
                    return
                }
            }
            followOnScreenTerminalSettings()
            if terminalSettings.agentTypesFreely != oldValue.agentTypesFreely {
                approvalCoordinator.setTypeFreelyDefault(agentApprovalPolicy().typeFreely)
            }
        }
    }
    private(set) var terminalSettingsSaveFailed = false
    /// Each server's `@voicemux-*` tmux options, parsed, by server ID: the cached ones until the session's first
    /// read, then the live ones. A server that opts out (`usesTmuxConfig` off) has none.
    private(set) var tmuxConfigs: [UUID: TmuxVoiceMuxConfig] = [:] {
        didSet { followOnScreenTerminalSettings() }
    }
    /// This device's shortcuts, which the toolbar's device additions name; `setDeviceShortcuts` follows the
    /// shortcut store.
    private(set) var deviceShortcuts: [Shortcut] = []
    /// The tmux aliases hidden from the palette on this device, as the shortcut store keys them; the agent skips
    /// them. `setTmuxHiddenAliasKeys` follows the store.
    private(set) var tmuxHiddenAliasKeys: [String] = []
    /// The tmux config cache's writes, run one after another so a delete never lands before an earlier save.
    private var tmuxConfigCacheWrites: Task<Void, Never>?
    /// The spelling words each server's tmux config gives the composers.
    let composerWords: TmuxComposerWords
    /// Whether each workspace's window was split when last seen, which a cold attach is sized by.
    private let windowSplitMemory: TmuxWindowSplitMemory
    /// Each server's words file being read, by the path it was asked for.
    private var wordsFileLoads: [UUID: (path: String, task: Task<Void, Never>)] = [:]
    private(set) var activeSessions: [ActiveTerminalSession] = [] {
        didSet {
            refreshAgentContext()
            refreshComposerDraftPane()
            rememberShownServer()
        }
    }
    /// The server of the session last on screen, in memory only; `lastShownServerID` reads it.
    private var lastShownServerRecord: SavedServer.ID?
    private(set) var isSetupActionInProgress = false
    private(set) var sessionDiscoveries: [SavedServer.ID: ServerSessionDiscovery] = [:]

    /// The agent conversation, which outlives switching sessions and screens.
    let agent: AgentSession
    /// The message composer, shared by every session. Its dictation hands the microphone to the agent's voice.
    let composer: GhosttyComposerModel
    /// Keeps `composer`'s draft across launches for the pane on screen; nil when the dependencies keep no drafts.
    let composerDrafts: ComposerDraftPersistence?
    /// The runtime whose pane `composerDrafts` follows, and the subscription that follows it.
    private var composerDraftRuntimeID: ObjectIdentifier?
    private var composerDraftObservation: AnyCancellable?
    /// Hands the microphone between `composer`'s dictation and the agent's voice conversation.
    let agentAudio: AgentAudioCoordinator
    /// The agent's saved configuration, read at launch and again by `reloadAgentConfiguration()`.
    private(set) var agentConfiguration: AgentConfiguration?
    /// Where the user is, as the agent is told: at a conversation's start and, while one is live, on each change.
    private(set) var agentContext: AgentContextSnapshot = .home
    /// The runtime whose topology `agentContext` follows, and the subscription that follows it.
    private var agentContextRuntimeID: ObjectIdentifier?
    private var agentContextObservation: AnyCancellable?
    /// What the current conversation knows of `agentContext`: set at its start, advanced by each update.
    private var agentContextTold: AgentContextSnapshot?
    /// The newest context update, which the next one waits for.
    private var agentContextPush: Task<Void, Never>?
    private var agentPhaseObservation: AnyCancellable?
    /// The UI-test settings (`VOICEMUX_UI_TEST_AGENT_*`) the agent's router, policy and highlights read, from the
    /// dependencies; none in Release.
    private var agentTestEnvironment: [String: String] {
#if DEBUG || VOICEMUX_LIVE_UI_TESTING
        dependencies.agentTestEnvironment
#else
        [:]
#endif
    }
    /// The tool calls waiting for the user, for the approval UI.
    let approvals = AgentApprovalCenter()
    /// Runs the agent's tool calls against this model.
    @ObservationIgnored private(set) lazy var router = VoiceMuxToolRouter(
        control: makeAgentControl(),
        policy: agentApprovalPolicy(),
        approvals: approvals,
        redactor: AgentSecretRedactor()
    )
    /// Answers `approvals` for the user, times them out, and cancels them when the conversation ends.
    @ObservationIgnored private(set) lazy var approvalCoordinator = AgentApprovalCoordinator(
        center: approvals,
        router: router,
        session: agent,
        typeFreelyDefault: agentApprovalPolicy().typeFreely
    )

    /// What the terminal on screen outlines for the agent: the request under review and the tools it runs.
    @ObservationIgnored private(set) lazy var agentHighlights = AgentHighlightModel(
        tracker: router.activity,
        approvals: approvalCoordinator,
        screen: { [weak self] in self?.router.control.screen ?? .home },
        linger: AgentHighlightModel.linger(environment: agentTestEnvironment)
    )

    /// Tells VoiceOver what the agent did as each tool call it runs ends.
    @ObservationIgnored private(set) lazy var agentAnnouncer = AgentActionAnnouncer(tracker: router.activity)

    /// Shows where an action the agent runs out of sight acts, for the chip that names it
    /// (`AgentOffscreenActivity.show`).
    func showAgentActivity(_ activity: AgentOffscreenActivity) async {
        await AgentOffscreenActivity.show(activity, control: router.control)
    }

    /// What the approval cards say, and their answers, for the drawer.
    @ObservationIgnored private(set) lazy var approvalCards = AgentApprovalCardStore(
        center: approvals,
        coordinator: approvalCoordinator,
        session: agent,
        screen: { [weak self] in self?.router.control.screen ?? .home }
    )

    /// Whether the terminal can be seen: the app is in the foreground and the voice screen doesn't cover it. A
    /// pane draws its first frame, and so takes input, only then; one already drawn keeps taking input.
    var terminalIsOnScreen: Bool {
        (currentAppLifecyclePhase ?? .active) == .active && agent.presentation != .voice
    }

    /// The default policy, typing freely as Settings says. UI tests can let the agent type freely with
    /// `VOICEMUX_UI_TEST_AGENT_TYPE_FREELY=1` too, so act tools run without an approval UI.
    private func agentApprovalPolicy() -> AgentApprovalPolicy {
        var policy = AgentApprovalPolicy()
        policy.typeFreely = terminalSettings.agentTypesFreely
#if DEBUG || VOICEMUX_LIVE_UI_TESTING
        if agentTestEnvironment["VOICEMUX_UI_TEST_AGENT_TYPE_FREELY"] == "1" {
            policy.typeFreely = true
        }
#endif
        return policy
    }

    private func makeAgentControl() -> any VoiceMuxAppControlling {
        let live = VoiceMuxAppControl(model: self)
#if DEBUG || VOICEMUX_LIVE_UI_TESTING
        if agentTestEnvironment["VOICEMUX_UI_TEST_AGENT_CONTROL"] == "recording" {
            return RecordingVoiceMuxAppControl(wrapping: live, environment: agentTestEnvironment)
        }
#endif
        return live
    }

    var setupSessionID: UUID? {
        currentSetupID
    }

    /// Follows the shortcut store, whose shortcuts the toolbar's device additions name.
    func setDeviceShortcuts(_ shortcuts: [Shortcut]) {
        guard deviceShortcuts != shortcuts else { return }
        deviceShortcuts = shortcuts
    }

    /// Follows the shortcut store's tmux aliases hidden from the palette.
    func setTmuxHiddenAliasKeys(_ keys: [String]) {
        tmuxHiddenAliasKeys = keys
    }

    /// The toolbar of a session on `serverID`: the server's tmux list, else this device's keys, then this
    /// device's additions, for the app in the session's focused pane (`profile`; the server's `default` list when
    /// it names no profile).
    func toolbarItems(serverID: UUID, profile: String? = nil) -> [InputSurfaceItem] {
        inputSurfaceItems(.toolbar, serverID: serverID, profile: profile)
    }

    /// The composer row of a session on `serverID`, resolved as its toolbar is; it may be empty.
    func composerItems(serverID: UUID, profile: String? = nil) -> [InputSurfaceItem] {
        inputSurfaceItems(.composer, serverID: serverID, profile: profile)
    }

    private func inputSurfaceItems(
        _ kind: TmuxInputSurfaceKind,
        serverID: UUID,
        profile: String?
    ) -> [InputSurfaceItem] {
        InputSurfaceResolver.items(
            kind: kind,
            profile: profile,
            config: tmuxConfigs[serverID],
            settings: effectiveTerminalSettings(serverID: serverID),
            shortcuts: deviceShortcuts
        )
    }

    /// Counts the focused panes' app changes, which `focusedProfile(for:)` reads so its views follow them.
    private var focusedPaneAppRevision = 0

    /// The app in the session's focused pane, which names its toolbar profile; nil until the pane's app is known.
    func focusedProfile(for session: ActiveTerminalSession) -> String? {
        // The pane's app lives on the screen model, outside this model's observation; reading the revision makes a
        // view that asks here redraw when the app changes.
        _ = focusedPaneAppRevision
        guard case .tmux(let model)? = terminalRuntimes[TerminalRuntimeAttemptKey(session: session)] else { return nil }
        return model.focusedPaneApp
    }

    var activeTerminalScreenEntries: [ActiveTerminalScreenEntry] {
        activeSessions.map { session in
            let runtime = terminalRuntime(for: session)
            let serverTarget = runtime.target
            let serverID = session.target.server.id
            let profile = focusedProfile(for: session)
            return ActiveTerminalScreenEntry(
                session: session,
                toolbarItems: toolbarItems(serverID: serverID, profile: profile),
                composerItems: composerItems(serverID: serverID, profile: profile),
                tmuxConfig: tmuxConfigs[serverID].map { TmuxSessionConfig(serverID: serverID, config: $0) },
                runtime: runtime,
                reconnectCarryover: reconnectCarryover(for: session.id),
                attachmentTransferServiceFactory: { [dependencies, serverTarget] in
                    dependencies.makeAttachmentTransferService(for: serverTarget)
                },
                terminalPreviewClientFactory: { [dependencies, serverTarget] in
                    dependencies.makeTerminalPreviewClient(for: serverTarget)
                },
                shellHistory: shellHistorySource(for: session, runtime: runtime)
            )
        }
    }

    /// Each session's shell history, read ahead for the toolbar's history menu; kept across reconnects, whose
    /// tmux server and panes are the same. Each follows Settings' Shell History limit.
    private var shellHistoryCaches: [SavedWorkspace.ID: ShellHistoryCache] = [:]

    private func shellHistorySource(for session: ActiveTerminalSession, runtime: TerminalRuntime) -> ShellHistorySource {
        let id = session.id
        let target = runtime.target
        let cache = shellHistoryCaches[id] ?? {
            let cache = ShellHistoryCache(
                limit: terminalSettings.shellHistoryLimit,
                paneCurrentCommand: { [weak self] pane in
                    guard let self,
                          let session = self.activeSessions.first(where: { $0.id == id }),
                          case .tmux(let model)? = self.terminalRuntimes[TerminalRuntimeAttemptKey(session: session)]
                    else { throw TmuxSessionController.PaneCurrentDirectoryError.paneUnavailable }
                    return try await model.paneCurrentCommand(pane)
                },
                // The controller those lookups reach: a reconnect brings another runtime, and with it another.
                connection: { [weak self] in
                    guard let self,
                          let session = self.activeSessions.first(where: { $0.id == id }),
                          case .tmux(let model)? = self.terminalRuntimes[TerminalRuntimeAttemptKey(session: session)],
                          let controller = model.session
                    else { return nil }
                    return ObjectIdentifier(controller)
                },
                read: { [dependencies] shell, limit in
                    try await dependencies.readShellHistory(for: target, shell: shell, limit: limit)
                }
            )
            shellHistoryCaches[id] = cache
            return cache
        }()
        // The pane's prompt hook, or Enter sent to it, reads its history again.
        switch runtime {
        case .tmux(let model):
            model.onShellHistoryBump = { [weak cache] pane, value in cache?.historyBumped(pane, value: value) }
            model.onEnterSent = { [weak cache] pane in cache?.enterSent(pane) }
            model.onShellHistoryPaneAppChange = { [weak cache] pane in cache?.paneAppChanged(pane) }
            model.onShellHistoryPanes = { [weak cache] panes in cache?.keepPanes(panes) }
            model.onShellHistoryServer = { [weak cache] server in cache?.attached(to: server) }
        }
        return ShellHistorySource(
            cache: cache,
            serverName: target.server.displayName,
            focusedPane: {
                switch runtime {
                case .tmux(let model): model.focusedPaneID
                }
            }
        )
    }

    /// The servers whose tmux can't run the shell history's prompt hook (before 3.2, which refuses the
    /// subscription it bumps): Settings doesn't offer to set it up for them.
    private(set) var shellHistoryHookUnsupportedServerIDs: Set<SavedServer.ID> = []

    func setShellHistoryHookSupport(_ supported: Bool, serverID: SavedServer.ID) {
        if supported {
            shellHistoryHookUnsupportedServerIDs.remove(serverID)
        } else {
            shellHistoryHookUnsupportedServerIDs.insert(serverID)
        }
    }

    /// Whether Settings offers Set Up Instant History for `serverID`'s sessions: not where its tmux refused the hook's
    /// subscription. With no server, or one not attached to yet, it's offered.
    func offersShellHistoryHookSetUp(serverID: SavedServer.ID?) -> Bool {
        guard let serverID else { return true }
        return !shellHistoryHookUnsupportedServerIDs.contains(serverID)
    }

    /// Each session's last screen and held input across reconnects, which replace its screen.
    private var reconnectCarryovers: [SavedWorkspace.ID: GhosttyReconnectCarryover] = [:]
    /// The pinch to resize text going on: its session, the size it started at, and the size it shows.
    private var textPinch: (id: SavedWorkspace.ID, start: Float32, shown: Float32)?

    func reconnectCarryover(for id: SavedWorkspace.ID) -> GhosttyReconnectCarryover {
        if let carryover = reconnectCarryovers[id] { return carryover }
        let carryover = GhosttyReconnectCarryover()
        reconnectCarryovers[id] = carryover
        return carryover
    }

    private let dependencies: VoiceMuxAppDependencies
    private let preparedTransportCoordinator: VoiceMuxPreparedTransportCoordinator
    private let librarySSHPrewarmCoordinator: VoiceMuxLibrarySSHPrewarmCoordinator
    private let terminalScreenModelFactory: TerminalScreenModelFactory
    private var terminalRuntimes: [TerminalRuntimeAttemptKey: TerminalRuntime] = [:]
    private var currentAppLifecyclePhase: GhosttyAppLifecyclePhase?
    /// Set on going to the background, cleared by the connection check on return.
    private var hasBeenInBackground = false
    /// Sessions that went to the background and have not had their foreground retry since. A retry started in
    /// the background can still be connecting when the app returns, so the runtime has no failure to report
    /// then; when it fails later, the foreground retry it is owed is made instead.
    private var foregroundReconnectOwed: Set<SavedWorkspace.ID> = []
    /// What happened around reconnects, for Settings' "Copy reconnect log".
    let reconnectLog: VoiceMuxReconnectLog
    /// Where the tmux config's reloads are logged; tests read their own.
    private let logger: VoiceMuxLogger
    private let networkPathObserver: any VoiceMuxNetworkPathObserving
    private var currentSetupID: UUID?
    private var activeSetupAction: SetupAction?
    private var editServerTrustSnapshot: EditServerTrustSnapshot?
    private var sessionRefreshes: [SavedServer.ID: SessionRefresh] = [:]
    /// A refresh waiting out a burst of tmux saying the server's sessions changed (`tmuxSessionsChanged`).
    private var sessionsChangedRefreshes: [SavedServer.ID: Task<Void, Never>] = [:]
    // Keep the user's order across library reloads, including reads started before a move.

    /// `makeNetworkPathObserver` gets what to run when the path changes and is usable; by default the device's.
    init(
        dependencies: VoiceMuxAppDependencies,
        terminalScreenModelFactory: TerminalScreenModelFactory? = nil,
        composer: GhosttyComposerModel = GhosttyComposerModel(),
        reconnectLog: VoiceMuxReconnectLog = .shared,
        logger: VoiceMuxLogger = .shared,
        composerVocabulary: ComposerVocabulary = .shared,
        windowSplitMemory: TmuxWindowSplitMemory = TmuxWindowSplitMemory(defaults: nil),
        makeNetworkPathObserver: (
            @escaping @Sendable () -> Void
        ) -> any VoiceMuxNetworkPathObserving = { VoiceMuxNetworkPathObserver(onUsablePathChange: $0) }
    ) {
        self.dependencies = dependencies
        self.reconnectLog = reconnectLog
        self.logger = logger
        self.composerWords = TmuxComposerWords(vocabulary: composerVocabulary)
        self.windowSplitMemory = windowSplitMemory
        let networkRelay = VoiceMuxNetworkPathRelay()
        self.networkPathObserver = makeNetworkPathObserver {
            Task { await dependencies.checkSSHConnections(reason: VoiceMuxSSHRootService.networkCheckReason) }
            Task { @MainActor in networkRelay.model?.networkBecameUsable() }
        }
        self.preparedTransportCoordinator = VoiceMuxPreparedTransportCoordinator { target in
            dependencies.makeTransport(for: target)
        }
        self.librarySSHPrewarmCoordinator = VoiceMuxLibrarySSHPrewarmCoordinator(
            limit: Self.libraryPrewarmServerLimit,
            authResolver: { server, snapshot in
                try await SSHAuthResolver(
                    credentialStore: dependencies.credentialStore
                ).resolve(server: server, in: snapshot)
            },
            sshConnectionPrewarmer: { target in
                await dependencies.prewarmSSHConnection(for: target)
            },
            logger: logger
        )
        self.terminalScreenModelFactory = terminalScreenModelFactory ?? Self.makeDefaultTerminalScreenModel
        let agentSource = AgentSessionSource()
        let agent = AgentSession(
            transportFactory: { try agentSource.makeTransport() },
            contextProvider: { agentSource.dynamicVariables() },
            composerHistory: ComposerHistoryStore.shared
        )
        self.agent = agent
        self.composer = composer
        composerDrafts = dependencies.composerDraftStore.map { ComposerDraftPersistence(store: $0, composer: composer) }
        self.agentAudio = AgentAudioCoordinator(
            session: agent,
            dictation: composer,
            permission: dependencies.agentMicrophonePermission
        )
        agentSource.model = self
        networkRelay.model = self
        agentAudio.isAgentSetUp = { [weak self] in
            !(self?.agentConfiguration?.agentID.isEmpty ?? true)
        }
        // What changed while the conversation was connecting is told once it is live. The publisher
        // announces the phase before it lands, so the update is sent without checking it again.
        agentPhaseObservation = agent.$phase
            .removeDuplicates()
            .sink { [weak self] phase in
                if phase == .live { self?.tellAgentContext() }
            }
        let router = self.router
        agent.toolHandler = { await router.handle($0) }
        agent.hostServerName = { [weak self] in self?.agentConfiguration?.hostServerName }
        _ = approvalCoordinator
        _ = approvalCards
        _ = agentHighlights
        _ = agentAnnouncer
    }

    deinit {
        MainActor.assumeIsolated {
            for refresh in sessionRefreshes.values {
                refresh.task.cancel()
            }
            stopAllTerminalRuntimes()
        }
    }

    func load() async {
        guard setupAllowsLibraryReload else { return }
        do {
#if DEBUG || VOICEMUX_LIVE_UI_TESTING
            try await dependencies.seedDebugConnectionIfRequested()
#endif

            await reloadAgentConfiguration()
            let terminalSettings = try await dependencies.settingsRepository.loadSettings()
            dependencies.applyHostKeyPolicy(allowInsecureRSA: terminalSettings.allowInsecureRSAHostKeys)
            let library = try await dependencies.profileRepository.loadSnapshot()
            // Cached tmux options apply from the start, so the library's prewarmed targets match the sessions.
            for server in library.servers {
                await loadCachedTmuxConfig(for: server)
            }
            guard setupAllowsLibraryReload else { return }
            self.terminalSettings = terminalSettings
            updateLibrary(library)
            state = .library
            scheduleLibrarySSHPrewarm(snapshot: library)
            // Each launch check is registered before load returns, so a later
            // request for the same server joins it instead of repeating it.
            refreshSessions()
        } catch {
            guard setupAllowsLibraryReload else { return }
            transitionToFailed(error)
        }
    }

    func showLibrary() async {
        guard setupAllowsLibraryReload else { return }
        do {
            let terminalSettings = try await dependencies.settingsRepository.loadSettings()
            dependencies.applyHostKeyPolicy(allowInsecureRSA: terminalSettings.allowInsecureRSAHostKeys)
            let library = try await dependencies.profileRepository.loadSnapshot()
            guard setupAllowsLibraryReload else { return }
            self.terminalSettings = terminalSettings
            updateLibrary(library)
            state = .library
            scheduleLibrarySSHPrewarm(snapshot: library)
        } catch {
            guard setupAllowsLibraryReload else { return }
            transitionToFailed(error)
        }
    }

    private var setupAllowsLibraryReload: Bool {
        activeSetupAction == nil && currentSetupID == nil && connectionSetup == nil
    }

    private func updateLibrary(_ snapshot: ConnectionLibrarySnapshot) {
        let previous = library
        library = snapshot
        forgetTmuxConfigsNoLongerUsed()
        applyTmuxConfigSwitches(since: previous)
    }

    /// Begins adding a server, unless a setup is already open. `inWizard` marks it as the setup wizard's, which
    /// shows its own fields, so the shell doesn't show its Add Server sheet for it.
    @discardableResult
    func beginNewServer(inWizard: Bool = false) -> Bool {
        guard activeSetupAction == nil, currentSetupID == nil else { return false }
        currentSetupID = UUID()
        isConnectionSetupInWizard = inWizard
        editServerTrustSnapshot = nil
        cancelLibrarySSHPrewarm()
        connectionSetup = ConnectionSetupState(
            draft: TmuxConnectionDraft(),
            mode: .newServer
        )
        return true
    }

    @discardableResult
    func beginNewWorkspace(for serverID: SavedServer.ID) -> Bool {
        guard activeSetupAction == nil, currentSetupID == nil else { return false }
        guard let server = library.server(id: serverID) else { return false }

        currentSetupID = UUID()
        editServerTrustSnapshot = nil
        cancelLibrarySSHPrewarm()
        let backend = lastUsedBackend(on: serverID)
        let workspace = SavedWorkspace(
            serverID: serverID,
            backend: backend,
            sessionName: backend.defaultSessionName
        )
        connectionSetup = ConnectionSetupState(
            draft: TmuxConnectionDraft(server: server, workspace: workspace),
            mode: .newWorkspace(serverID)
        )
        return true
    }

    /// A new session starts on the kind most recently opened on its server, else tmux.
    private func lastUsedBackend(on serverID: SavedServer.ID) -> SessionBackend {
        library.workspaces
            .filter { $0.serverID == serverID }
            .max { $0.lastOpenedAt < $1.lastOpenedAt }?
            .backend ?? .tmux
    }

    func beginEditServer(serverID: SavedServer.ID) async {
        await beginEditServer(serverID: serverID, reconnectWorkspaceID: nil)
    }

    func beginServerRepair(for workspaceID: SavedWorkspace.ID) async {
        guard let workspace = library.workspace(id: workspaceID) else {
            return
        }

        await beginEditServer(serverID: workspace.serverID, reconnectWorkspaceID: workspaceID)
    }

    func beginCredentialRepair(for workspaceID: SavedWorkspace.ID) async {
        guard let workspace = library.workspace(id: workspaceID) else {
            return
        }

        await beginEditServer(serverID: workspace.serverID, reconnectWorkspaceID: workspaceID)
    }

    private func beginEditServer(
        serverID: SavedServer.ID,
        reconnectWorkspaceID: SavedWorkspace.ID?,
        unsavedReconnect: SavedWorkspace? = nil
    ) async {
        guard activeSetupAction == nil, currentSetupID == nil else { return }
        guard let server = library.server(id: serverID) else { return }
        let setupID = UUID()
        currentSetupID = setupID
        editServerTrustSnapshot = nil

        let identity: SSHIdentity
        let credential: SSHCredential?
        do {
            (identity, credential) = try await loadDraftIdentityCredential(for: server)
        } catch {
            guard activeSetupAction == nil, currentSetupID == setupID else { return }
            finishSetupSession(setupID)
            transitionToFailed(error)
            return
        }
        guard activeSetupAction == nil, currentSetupID == setupID else { return }
        let workspace = reconnectWorkspaceID.flatMap { library.workspace(id: $0) }
            ?? unsavedReconnect
            ?? library.workspaces(for: serverID).first
            ?? SavedWorkspace(serverID: serverID, sessionName: "")
        do {
            editServerTrustSnapshot = EditServerTrustSnapshot(
                setupID: setupID,
                serverID: serverID,
                identity: try dependencies.trustedHostStore.identity(for: serverID)
            )
        } catch {
            finishSetupSession(setupID)
            transitionToFailed(error)
            return
        }
        cancelLibrarySSHPrewarm()
        connectionSetup = ConnectionSetupState(
            draft: TmuxConnectionDraft(
                server: server,
                workspace: workspace,
                identity: identity,
                credential: credential
            ),
            mode: .editServer(serverID, reconnectWorkspaceID: reconnectWorkspaceID, unsavedReconnect: unsavedReconnect)
        )
    }

    func beginEditWorkspace(serverID: SavedServer.ID, workspaceID: SavedWorkspace.ID) async {
        guard activeSetupAction == nil, currentSetupID == nil else { return }
        guard
            let server = library.server(id: serverID),
            let workspace = library.workspace(id: workspaceID)
        else {
            return
        }

        currentSetupID = UUID()
        editServerTrustSnapshot = nil
        cancelLibrarySSHPrewarm()
        connectionSetup = ConnectionSetupState(
            draft: TmuxConnectionDraft(server: server, workspace: workspace),
            mode: .editWorkspace(serverID, workspaceID)
        )
    }

    func updateDraft(_ mutation: (inout TmuxConnectionDraft) -> Void) {
        guard activeSetupAction == nil else { return }
        guard var setup = connectionSetup else { return }
        mutation(&setup.draft)
        setup.submissionIssue = nil
        connectionSetup = setup
    }

    func dismissSetupSubmissionIssue(
        _ issue: ConnectionSetupState.SubmissionIssue
    ) {
        guard activeSetupAction == nil,
              var setup = connectionSetup,
              setup.submissionIssue == issue else {
            return
        }
        setup.submissionIssue = nil
        connectionSetup = setup
    }

    @discardableResult
    func trustNewServerHostKey(
        _ challenge: SSHHostKeyTrustChallenge,
        setupSessionID: UUID?
    ) -> Bool {
        guard activeSetupAction == nil,
              let setupSessionID,
              currentSetupID == setupSessionID,
              var setup = connectionSetup,
              setup.mode == .newServer,
              setup.draft.serverID == challenge.serverID,
              setup.submissionIssue == .hostKeyTrustRequired(challenge) else {
            return false
        }

        do {
            try dependencies.trustedHostStore.trustHostKey(challenge)
            setup.submissionIssue = nil
            connectionSetup = setup
            return true
        } catch {
            setup.submissionIssue = .verificationFailed(error.localizedDescription)
            connectionSetup = setup
            return false
        }
    }

    func publicKeyInstallTarget(
        for draft: TmuxConnectionDraft
    ) throws -> SSHPublicKeyInstallTarget {
        let host = draft.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            throw SSHPublicKeyInstallDraftError.invalidHost
        }
        guard let port = draft.resolvedPort else {
            throw SSHPublicKeyInstallDraftError.invalidPort
        }
        let username = draft.username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !username.isEmpty else {
            throw SSHPublicKeyInstallDraftError.invalidUsername
        }
        let privateKey = draft.privateKeyCredential
        guard let inspection = try? privateKey.inspect() else {
            throw SSHPublicKeyInstallDraftError.invalidPrivateKey
        }

        return SSHPublicKeyInstallTarget(
            serverID: draft.serverID,
            host: host,
            port: port,
            username: username,
            privateKey: privateKey,
            publicKeyLine: inspection.publicKeyLine
        )
    }

    func preflightPublicKeyInstallation(
        _ draft: TmuxConnectionDraft,
        setupSessionID: UUID?
    ) async throws -> SSHPublicKeyPreflightOutcome {
        try requireSetupInstallerAccess(setupSessionID)
        return try await dependencies.publicKeyInstaller.preflight(
            publicKeyInstallTarget(for: draft)
        )
    }

    func appendPublicKey(
        _ draft: TmuxConnectionDraft,
        password: String,
        setupSessionID: UUID?
    ) async throws {
        try requireSetupInstallerAccess(setupSessionID)
        try await dependencies.publicKeyInstaller.append(
            publicKeyInstallTarget(for: draft),
            password: password
        )
    }

    func verifyPublicKeyInstallation(
        _ draft: TmuxConnectionDraft,
        setupSessionID: UUID?
    ) async throws {
        try requireSetupInstallerAccess(setupSessionID)
        try await dependencies.publicKeyInstaller.verify(
            publicKeyInstallTarget(for: draft)
        )
    }

    func trustSetupHostKey(
        _ challenge: SSHHostKeyTrustChallenge,
        setupSessionID: UUID?
    ) throws {
        try requireSetupInstallerAccess(setupSessionID)
        try dependencies.trustedHostStore.trustHostKey(challenge)
    }

    private func requireSetupInstallerAccess(_ setupSessionID: UUID?) throws {
        guard activeSetupAction == nil,
              let setupSessionID,
              currentSetupID == setupSessionID,
              connectionSetup != nil else {
            throw CancellationError()
        }
    }

    func cancelSetup() {
        guard let setup = connectionSetup else { return }
        guard let action = beginSetupAction() else { return }
        defer { finishSetupAction(action) }

        switch setup.mode {
        case .newServer:
            dependencies.closeIdleSSHConnections(forServerID: setup.draft.serverID)
            do {
                try dependencies.trustedHostStore.deleteIdentity(for: setup.draft.serverID)
            } catch {
                VoiceMuxLog.warning(.settings, "trustedHost.provisionalCleanupFailed", ["server_id": setup.draft.serverID.uuidString], error: error)
            }
        case .editServer(let serverID, _, _):
            do {
                try restoreEditServerTrustSnapshot(
                    for: serverID,
                    setupID: action.setupID
                )
            } catch {
                finishSetupSession(action.setupID)
                transitionToFailed(error)
                return
            }
        default:
            break
        }
        discardEditServerTrustSnapshot(setupID: action.setupID)
        finishSetupSession(action.setupID)
        if state == .library {
            scheduleLibrarySSHPrewarm(snapshot: library)
        }
    }

    @discardableResult
    func saveAndConnect() async -> SavedServer.ID? {
        guard let setup = connectionSetup else { return nil }
        guard let action = beginSetupAction() else { return nil }
        defer { finishSetupAction(action) }

        switch setup.mode {
        case .editServer(let serverID, let reconnectWorkspaceID, let unsavedReconnect):
            await saveServer(
                setup,
                serverID: serverID,
                reconnectWorkspaceID: reconnectWorkspaceID,
                unsavedReconnect: unsavedReconnect,
                action: action
            )
            return nil

        case .editWorkspace(let serverID, let workspaceID):
            await saveWorkspace(
                setup,
                serverID: serverID,
                workspaceID: workspaceID,
                action: action
            )
            return nil

        case .newServer:
            return await saveNewServer(setup, action: action)

        case .newWorkspace(let serverID):
            await saveNewWorkspaceAndConnect(setup, serverID: serverID, action: action)
            return nil
        }
    }

    private func saveNewServer(
        _ setup: ConnectionSetupState,
        action: SetupAction
    ) async -> SavedServer.ID? {
        switch TmuxConnectionDraftValidator.validateServer(
            setup.draft,
            existingServerID: nil
        ) {
        case .invalid(let validation):
            connectionSetup = setupWithValidation(validation, from: setup)
            return nil

        case .valid(let submission):
            let identityCredential: SSHIdentityCredentialPair
            do {
                identityCredential = try makeIdentityCredentialPair(from: submission)
            } catch {
                connectionSetup = setupWithValidation(
                    privateKeyValidation(from: error),
                    from: setup
                )
                return nil
            }
            let identity = identityCredential.identity
            let server = submission.savedServer(identityID: identity.id)
            do {
                let sshAuth = try resolvedSSHAuth(
                    from: submission,
                    identityCredential: identityCredential
                )
                // Only SSH is checked: a server is valid before tmux is installed.
                try await dependencies.verifySSHAccess(
                    for: target(
                        server: server,
                        workspace: SavedWorkspace(serverID: server.id, sessionName: ""),
                        sshAuth: sshAuth
                    )
                )
                guard isCurrentSetupAction(action) else { return nil }
                return await persistVerifiedNewServer(
                    server,
                    identityCredential: identityCredential,
                    setup: setup,
                    action: action
                )
            } catch is CancellationError {
                return nil
            } catch TrustedHostStoreError.hostKeyTrustRequired(let challenge) {
                guard isCurrentSetupAction(action) else { return nil }
                connectionSetup = setupWithSubmissionIssue(
                    .hostKeyTrustRequired(challenge),
                    from: setup
                )
                return nil
            } catch {
                guard isCurrentSetupAction(action) else { return nil }
                VoiceMuxLog.warning(.settings, "server.verifyFailed", [:], error: error)
                connectionSetup = setupWithSubmissionIssue(
                    .verificationFailed(Self.newServerVerificationMessage(for: error)),
                    from: setup
                )
                return nil
            }
        }
    }

    private func persistVerifiedNewServer(
        _ server: SavedServer,
        identityCredential: SSHIdentityCredentialPair,
        setup: ConnectionSetupState,
        action: SetupAction
    ) async -> SavedServer.ID? {
        let identity = identityCredential.identity
        var savedCredential = false
        var savedIdentity = false
        var savedServer = false
        do {
            if let credential = identityCredential.credential {
                try await dependencies.credentialStore.saveCredential(
                    credential,
                    identityID: identity.id
                )
                savedCredential = true
            }
            try await dependencies.profileRepository.saveIdentity(identity)
            savedIdentity = true
            try await dependencies.profileRepository.saveServer(server)
            savedServer = true
            logger.log(.info, .settings, "server.added", ["server_id": server.id.uuidString, "port": server.port])
            updateLibrary(try await dependencies.profileRepository.loadSnapshot())
            guard isCurrentSetupAction(action) else { return nil }
            finishSetupSession(action.setupID)
            refreshSessions(for: server.id)
            scheduleLibrarySSHPrewarm(snapshot: library)
            return server.id
        } catch {
            if !savedServer && savedIdentity {
                do {
                    try await dependencies.profileRepository.deleteIdentity(id: identity.id)
                } catch {
                    VoiceMuxLog.warning(.settings, "server.identityCleanupFailed", error: error)
                }
            }
            if !savedServer {
                await cleanupCreatedCredential(identity, savedCredential: savedCredential)
                guard isCurrentSetupAction(action) else { return nil }
                VoiceMuxLog.error(.settings, "server.saveFailed", error: error)
                connectionSetup = setupWithSubmissionIssue(.saveFailed, from: setup)
                return nil
            }
            transitionToFailed(error)
            return nil
        }
    }

    private func saveServer(
        _ setup: ConnectionSetupState,
        serverID: SavedServer.ID,
        reconnectWorkspaceID: SavedWorkspace.ID?,
        unsavedReconnect: SavedWorkspace?,
        action: SetupAction
    ) async {
        guard isCurrentSetupAction(action) else { return }
        switch TmuxConnectionDraftValidator.validateServer(
            setup.draft,
            existingServerID: serverID
        ) {
        case .invalid(let validation):
            connectionSetup = setupWithValidation(validation, from: setup)

        case .valid(let submission):
            let updatedIdentityCredential: SSHIdentityCredentialPair
            let previousIdentity: SSHIdentity
            do {
                guard let existingServer = library.server(id: serverID) else {
                    throw ConnectionProfileRepositoryError.missingServer(serverID)
                }
                guard let identity = library.identity(id: existingServer.identityID) else {
                    throw SSHAuthResolverError.missingIdentity(existingServer.identityID)
                }
                previousIdentity = identity
                updatedIdentityCredential = try makeUpdatedIdentityCredentialPair(
                    from: submission,
                    existingIdentity: identity
                )
            } catch let error as SSHPrivateKeyInspectionError {
                connectionSetup = setupWithValidation(
                    privateKeyValidation(from: error),
                    from: setup
                )
                return
            } catch {
                failEditServerSave(error, serverID: serverID, action: action)
                return
            }

            do {
                guard library.server(id: serverID) != nil else {
                    throw ConnectionProfileRepositoryError.missingServer(serverID)
                }

                invalidateSessionRefresh(for: serverID)
                // However this save ends, check the server's sessions again
                // against the profile it leaves saved. A check started during
                // the save would carry the old profile and be dropped as stale.
                // From saving the server until the library is reloaded, the
                // library still has the old profile, and a check would sign in
                // to the old address with the new credential. A save that ends
                // there leaves the app failed, and the next launch checks again.
                var libraryMatchesSavedServer = true
                defer {
                    invalidateSessionRefresh(for: serverID)
                    if libraryMatchesSavedServer {
                        refreshSessions(for: serverID)
                    }
                }
                let server = submission.savedServer(identityID: updatedIdentityCredential.identity.id)
                cancelLibrarySSHPrewarm()
                let previousCredential = try await dependencies.credentialStore.loadCredential(
                    identityID: updatedIdentityCredential.identity.id
                )
                guard isCurrentSetupAction(action) else { return }
                try await replaceCredential(
                    updatedIdentityCredential.credential,
                    identityID: updatedIdentityCredential.identity.id
                )
                guard isCurrentSetupAction(action) else {
                    await restoreCredential(
                        previousCredential,
                        identityID: updatedIdentityCredential.identity.id
                    )
                    return
                }
                do {
                    try await dependencies.profileRepository.saveIdentity(
                        updatedIdentityCredential.identity
                    )
                    guard isCurrentSetupAction(action) else {
                        await restoreCredential(
                            previousCredential,
                            identityID: updatedIdentityCredential.identity.id
                        )
                        await restoreIdentity(previousIdentity)
                        return
                    }
                    let previous = library.server(id: server.id)
                    try await dependencies.profileRepository.saveServer(server)
                    logger.log(.info, .settings, "server.edited", [
                        "server_id": server.id.uuidString, "port": server.port,
                        "host_changed": previous.map { $0.host != server.host || $0.port != server.port } ?? false,
                        "live_sessions": activeSessions.filter { $0.target.server.id == server.id }.count,
                    ])
                    libraryMatchesSavedServer = false
                    guard isCurrentSetupAction(action) else { return }
                    discardEditServerTrustSnapshot(setupID: action.setupID)
                } catch {
                    await restoreCredential(
                        previousCredential,
                        identityID: updatedIdentityCredential.identity.id
                    )
                    await restoreIdentity(previousIdentity)
                    throw error
                }
                let library = try await dependencies.profileRepository.loadSnapshot()
                guard isCurrentSetupAction(action) else { return }
                updateLibrary(library)
                libraryMatchesSavedServer = true
                await loadCachedTmuxConfig(for: server)
                let updatedSSHAuth = try await resolveSSHAuth(for: server)
                guard isCurrentSetupAction(action) else { return }
                closePreparedTransports(forServerID: server.id)
                dependencies.closeIdleSSHConnections(forServerID: server.id)
                VoiceMuxActiveSessionCollection.refreshServer(
                    server,
                    sshAuth: updatedSSHAuth,
                    in: &activeSessions
                )
                refreshDisconnectedTerminalRuntimes(serverID: server.id)

                guard let reconnectWorkspaceID else {
                    finishSetupSession(action.setupID)
                    if var workspace = unsavedReconnect {
                        // A discovered session: activate, then save it as connect does for any discovered
                        // open, so it shows in Recent Sessions and the terminal's repair buttons find it.
                        workspace.lastOpenedAt = Date()
                        activate(server: server, workspace: workspace, sshAuth: updatedSSHAuth)
                        do {
                            try await dependencies.profileRepository.saveProfile(server: server, workspace: workspace)
                            updateLibrary(try await dependencies.profileRepository.loadSnapshot())
                        } catch {
                            // The session is already active; failing to persist it must not tear it down.
                        }
                    } else {
                        scheduleLibrarySSHPrewarm(snapshot: library)
                    }
                    return
                }

                guard var workspace = library.workspace(id: reconnectWorkspaceID) else {
                    finishSetupSession(action.setupID)
                    scheduleLibrarySSHPrewarm(snapshot: library)
                    return
                }

                workspace.lastOpenedAt = Date()
                try await dependencies.profileRepository.saveWorkspace(workspace)
                guard isCurrentSetupAction(action) else { return }
                let reloadedLibrary = try await dependencies.profileRepository.loadSnapshot()
                guard isCurrentSetupAction(action) else { return }
                updateLibrary(reloadedLibrary)
                finishSetupSession(action.setupID)
                activate(
                    server: server,
                    workspace: workspace,
                    sshAuth: updatedSSHAuth
                )
            } catch {
                failEditServerSave(error, serverID: serverID, action: action)
            }
        }
    }

    private func failEditServerSave(
        _ error: any Error,
        serverID: SavedServer.ID,
        action: SetupAction
    ) {
        guard isCurrentSetupAction(action) else { return }
        do {
            try restoreEditServerTrustSnapshot(
                for: serverID,
                setupID: action.setupID
            )
        } catch let restoreError {
            VoiceMuxLog.error(.settings, "trustedHost.restoreFailed", error: restoreError)
        }
        finishSetupSession(action.setupID)
        transitionToFailed(error)
    }

    private func restoreEditServerTrustSnapshot(
        for serverID: SavedServer.ID,
        setupID: UUID
    ) throws {
        guard let snapshot = editServerTrustSnapshot,
              snapshot.setupID == setupID,
              snapshot.serverID == serverID else {
            return
        }
        try dependencies.trustedHostStore.restoreIdentity(
            snapshot.identity,
            for: serverID
        )
        editServerTrustSnapshot = nil
    }

    private func discardEditServerTrustSnapshot(setupID: UUID) {
        guard editServerTrustSnapshot?.setupID == setupID else { return }
        editServerTrustSnapshot = nil
    }

    private func beginSetupAction() -> SetupAction? {
        guard activeSetupAction == nil, let currentSetupID else { return nil }
        let action = SetupAction(id: UUID(), setupID: currentSetupID)
        activeSetupAction = action
        isSetupActionInProgress = true
        return action
    }

    private func finishSetupAction(_ action: SetupAction) {
        guard activeSetupAction == action else { return }
        activeSetupAction = nil
        isSetupActionInProgress = false
        guard currentSetupID == action.setupID else { return }
        guard connectionSetup != nil else {
            finishSetupSession(action.setupID)
            return
        }
    }

    private func isCurrentSetupAction(_ action: SetupAction) -> Bool {
        activeSetupAction == action && currentSetupID == action.setupID
    }

    private func finishSetupSession(_ setupID: UUID?) {
        guard currentSetupID == setupID else { return }
        connectionSetup = nil
        currentSetupID = nil
        isConnectionSetupInWizard = false
        if editServerTrustSnapshot?.setupID == setupID {
            editServerTrustSnapshot = nil
        }
    }

    private func saveNewWorkspaceAndConnect(
        _ setup: ConnectionSetupState,
        serverID: SavedServer.ID,
        action: SetupAction
    ) async {
        guard isCurrentSetupAction(action) else { return }
        switch TmuxConnectionDraftValidator.validateWorkspace(
            setup.draft,
            serverID: serverID,
            existingWorkspaceID: nil
        ) {
        case .invalid(let validation):
            connectionSetup = setupWithValidation(validation, from: setup)

        case .valid(let submission):
            do {
                guard let server = library.server(id: serverID) else {
                    finishSetupSession(action.setupID)
                    if state == .library {
                        scheduleLibrarySSHPrewarm(snapshot: library)
                    }
                    return
                }

                cancelLibrarySSHPrewarm()
                try await dependencies.profileRepository.saveWorkspace(submission.workspace)
                updateLibrary(try await dependencies.profileRepository.loadSnapshot())

                await loadCachedTmuxConfig(for: server)
                let sshAuth = try await resolveSSHAuth(for: server)

                finishSetupSession(action.setupID)
                activate(
                    server: server,
                    workspace: submission.workspace,
                    sshAuth: sshAuth,
                    opening: .create
                )
            } catch {
                transitionToFailed(error)
            }
        }
    }

    /// The menu renamed a session in tmux: its saved workspace takes tmux's name for it, so the session reattaches
    /// by that name, and so does the open session's target. A save that fails leaves the old name, logged.
    func recordRenamedSession(_ id: SavedWorkspace.ID, to name: String) async {
        guard var workspace = library.workspace(id: id), workspace.sessionName != name else { return }
        workspace.sessionName = name
        do {
            try await dependencies.profileRepository.saveWorkspace(workspace)
            updateLibrary(try await dependencies.profileRepository.loadSnapshot())
            VoiceMuxActiveSessionCollection.refreshWorkspace(workspace, in: &activeSessions)
        } catch {
            let nsError = error as NSError
            VoiceMuxLog.error(.app, "menu.renameSession.saveFailed", ["domain": nsError.domain, "code": nsError.code])
        }
    }

    private func saveWorkspace(
        _ setup: ConnectionSetupState,
        serverID: SavedServer.ID,
        workspaceID: SavedWorkspace.ID,
        action: SetupAction
    ) async {
        guard isCurrentSetupAction(action) else { return }
        switch TmuxConnectionDraftValidator.validateWorkspace(
            setup.draft,
            serverID: serverID,
            existingWorkspaceID: workspaceID
        ) {
        case .invalid(let validation):
            connectionSetup = setupWithValidation(validation, from: setup)

        case .valid(let submission):
            do {
                cancelLibrarySSHPrewarm()
                var workspace = submission.workspace
                if let existing = library.workspace(id: workspaceID) {
                    workspace.lastOpenedAt = existing.lastOpenedAt
                }

                try await dependencies.profileRepository.saveWorkspace(workspace)
                updateLibrary(try await dependencies.profileRepository.loadSnapshot())
                closePreparedTransport(for: workspace.id)
                VoiceMuxActiveSessionCollection.refreshWorkspace(
                    workspace,
                    in: &activeSessions
                )
                finishSetupSession(action.setupID)
                scheduleLibrarySSHPrewarm(snapshot: library)
            } catch {
                transitionToFailed(error)
            }
        }
    }

    private func setupWithValidation(
        _ validation: TmuxConnectionDraftValidation,
        from setup: ConnectionSetupState
    ) -> ConnectionSetupState {
        var updated = setup
        updated.validation = validation
        updated.submissionIssue = nil
        return updated
    }

    private func setupWithSubmissionIssue(
        _ issue: ConnectionSetupState.SubmissionIssue,
        from setup: ConnectionSetupState
    ) -> ConnectionSetupState {
        var updated = setup
        updated.submissionIssue = issue
        return updated
    }

    func connect(to workspaceID: SavedWorkspace.ID) async {
        guard
            let workspace = library.workspace(id: workspaceID),
            let server = library.server(id: workspace.serverID)
        else {
            GhosttyRuntimeTrace.flowEnd(
                sessionOpenFlowID(workspaceID),
                event: "model.connect.missingProfile",
                fields: ["workspaceID": workspaceID.uuidString]
            )
            return
        }

        await connect(server: server, workspace: workspace)
    }

    /// Opens a session that discovery found on a server, through its saved session if there is one.
    func connectToDiscoveredSession(
        _ locator: SessionLocator,
        on serverID: SavedServer.ID
    ) async {
        guard !locator.name.isEmpty,
              let server = library.server(id: serverID) else {
            return
        }
        let workspace = library.workspaces(for: serverID).first {
            $0.locator == locator
        } ?? SavedWorkspace(serverID: serverID, backend: locator.backend, sessionName: locator.name)
        await connect(server: server, workspace: workspace)
    }

    private func connect(
        server: SavedServer,
        workspace: SavedWorkspace
    ) async {
        let workspaceID = workspace.id
        let flow = sessionOpenFlowID(workspaceID)
        GhosttyRuntimeTrace.flowEvent(
            flow,
            event: "model.connect.begin",
            fields: ["workspaceID": workspaceID.uuidString]
        )
        cancelSessionRefreshForInteractiveConnection(serverID: server.id)

        let sshAuth: ResolvedSSHAuth
        do {
            sshAuth = try await resolveSSHAuth(for: server)
        } catch SSHAuthResolverError.missingCredential {
            // Without its saved key the server needs another one, which Edit Server takes, then connects.
            let isSaved = library.workspace(id: workspaceID) != nil
            await beginEditServer(
                serverID: server.id,
                reconnectWorkspaceID: isSaved ? workspaceID : nil,
                unsavedReconnect: isSaved ? nil : workspace
            )
            return
        } catch {
            GhosttyRuntimeTrace.flowEnd(
                flow,
                event: "model.connect.authResolutionFailed",
                fields: [
                    "workspaceID": workspaceID.uuidString,
                    "server": server.displayName,
                    "error": String(describing: error),
                ]
            )
            transitionToFailed(error)
            return
        }

        var openedWorkspace = workspace
        openedWorkspace.lastOpenedAt = Date()
        await loadCachedTmuxConfig(for: server)

        // Activate before the bookkeeping so the screen builds while
        // lastOpenedAt is saved and the library reloads. The awaits stay
        // sequential in this call so a later delete or edit cannot interleave
        // with a dangling save and resurrect a removed profile.
        activate(server: server, workspace: openedWorkspace, sshAuth: sshAuth)

        do {
            try await dependencies.profileRepository.saveProfile(server: server, workspace: openedWorkspace)
            GhosttyRuntimeTrace.flowEvent(
                flow,
                event: "model.connect.profileSaved",
                fields: [
                    "server": server.displayName,
                    "session": openedWorkspace.sessionName,
                ]
            )
            updateLibrary(try await dependencies.profileRepository.loadSnapshot())
            GhosttyRuntimeTrace.flowEvent(flow, event: "model.connect.libraryReloaded")
        } catch {
            // The session is already active; failing to persist
            // bookkeeping must not tear it down.
            GhosttyRuntimeTrace.flowEvent(
                flow,
                event: "model.connect.profileSaveFailed",
                fields: ["error": String(describing: error)]
            )
        }
    }

    func sessionDiscovery(
        for serverID: SavedServer.ID?
    ) -> ServerSessionDiscovery {
        guard let serverID else { return .idle }
        return sessionDiscoveries[serverID] ?? .idle
    }

    func discoveryNotices(for serverID: SavedServer.ID) -> ServerDiscoveryNotices {
        guard library.server(id: serverID) != nil else { return .none }
        return sessionDiscovery(for: serverID).notices
    }

    func refreshSessions() {
        for server in library.servers {
            refreshSessions(for: server.id)
        }
    }

    /// Coalesces launch and explicit refresh requests for one server. A
    /// completed result must still match the server profile it started with;
    /// editing or deleting that server makes the result stale.
    func refreshSessions(for serverID: SavedServer.ID) {
        guard sessionRefreshes[serverID] == nil,
              let server = library.server(id: serverID) else {
            return
        }

        let refreshID = UUID()
        sessionDiscoveries[serverID] = sessionDiscovery(for: serverID)
            .mapping { $0.startingRefresh() }
        let requestedAt = GhosttyRuntimeTrace.nowNanos()
        // Home's lists are what the user waits for: at utility priority, dictation's model warming up as the app
        // became active held a launch's refreshes back by 700 ms on a phone in Low Power Mode.
        let task = Task(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            VoiceMuxLog.info(.ssh, "sessions.refreshStarted", [
                "server_id": serverID.uuidString,
                "wait_ms": GhosttyRuntimeTrace.elapsedMilliseconds(from: requestedAt),
            ])
            await self.performSessionRefresh(
                for: server,
                refreshID: refreshID
            )
        }
        sessionRefreshes[serverID] = SessionRefresh(id: refreshID, task: task)
        if sessionDiscovery(for: serverID).tmux.withholdsSavedSessions {
            Task { [weak self] in
                try? await Task.sleep(for: Self.firstSessionListWait)
                guard let self, self.sessionRefreshes[serverID]?.id == refreshID else { return }
                self.sessionDiscoveries[serverID] = self.sessionDiscovery(for: serverID)
                    .mapping { $0.releasingSavedSessions() }
            }
        }
    }

    /// How long a server's saved sessions wait for its first list of sessions before showing anyway: a list that
    /// comes by then shows only those tmux still has, and a slower one (a server that doesn't answer, a sign-in
    /// that waits on the user) doesn't keep them from being tried. A list takes about a second over Tailscale, and
    /// about nine round trips (connect, key exchange, sign-in, the command): under three seconds at 300 ms each.
    static let firstSessionListWait: Duration = .seconds(3)

    /// How long tmux's word that the server's sessions changed waits for more of it, so a burst (a script making
    /// several sessions) lists them once.
    static let sessionsChangedSettle: Duration = .milliseconds(300)

    /// tmux said a session on `serverID` was made or killed, by anyone: its sessions are listed again once a burst
    /// has passed, so the menu and Home show the change while they're open.
    func tmuxSessionsChanged(serverID: SavedServer.ID) {
        sessionsChangedRefreshes[serverID]?.cancel()
        sessionsChangedRefreshes[serverID] = Task { [weak self] in
            try? await Task.sleep(for: Self.sessionsChangedSettle)
            guard !Task.isCancelled, let self else { return }
            self.sessionsChangedRefreshes[serverID] = nil
            VoiceMuxLog.debug(.app, "sessions.changedRefresh")
            self.refreshSessions(for: serverID)
        }
    }

    func refreshSessionsAndWait(for serverID: SavedServer.ID) async {
        refreshSessions(for: serverID)
        guard let refresh = sessionRefreshes[serverID] else { return }
        await refresh.task.value
    }

    func trustSessionDiscoveryHostKey(_ challenge: SSHHostKeyTrustChallenge) {
        guard library.server(id: challenge.serverID) != nil,
              sessionDiscovery(for: challenge.serverID).hostKeyChallenge == challenge else {
            return
        }

        do {
            try dependencies.trustedHostStore.trustHostKey(challenge)
            refreshSessions(for: challenge.serverID)
        } catch {
            sessionDiscoveries[challenge.serverID] = sessionDiscovery(
                for: challenge.serverID
            ).mapping { $0.failingRefresh() }
        }
    }

    func showActiveSession(_ id: SavedWorkspace.ID) {
        GhosttyRuntimeTrace.flowEvent(
            sessionShowFlowID(id),
            event: "model.showActiveSession.begin",
            fields: ["workspaceID": id.uuidString]
        )
        guard VoiceMuxActiveSessionCollection.containsWorkspace(id, in: activeSessions) else {
            GhosttyRuntimeTrace.flowEnd(
                sessionShowFlowID(id),
                event: "model.showActiveSession.missing",
                fields: ["workspaceID": id.uuidString]
            )
            state = .library
            return
        }

        if VoiceMuxActiveSessionCollection.session(id, in: activeSessions)?.runtimeState.disconnectedReason != nil {
            reconnectActiveSession(id, source: .activeSessionTap)
            GhosttyRuntimeTrace.flowEnd(
                sessionShowFlowID(id),
                event: "model.showActiveSession.reconnect",
                fields: ["workspaceID": id.uuidString]
            )
            return
        }

        state = .terminal(id)
        GhosttyRuntimeTrace.flowEnd(
            sessionShowFlowID(id),
            event: "model.showActiveSession.end",
            fields: ["workspaceID": id.uuidString]
        )
    }

    func reconnectActiveSession(
        _ id: SavedWorkspace.ID,
        source: TerminalReconnectSource
    ) {
        guard let currentSession = VoiceMuxActiveSessionCollection.session(id, in: activeSessions) else {
            // The session closed under the button (or another screen's), so there is nothing to reconnect.
            logger.log(.error, .reconnect, "reconnect.failed", [
                "session": VoiceMuxReconnectLog.sessionTag(id), "source": source.traceLabel,
            ], error: ReconnectError.sessionNotOpen)
            state = .library
            return
        }

        GhosttyRuntimeTrace.flowBegin(
            sessionReconnectFlowID(id),
            event: "model.reconnect.begin",
            fields: [
                "source": source.traceLabel,
                "workspaceID": id.uuidString,
            ]
        )
        reconnectLog.record("reconnect.begin", [
            ("session", VoiceMuxReconnectLog.sessionTag(id)),
            ("source", source.traceLabel),
        ])
        VoiceMuxLog.info(.reconnect, "begin", [
            "session": VoiceMuxReconnectLog.sessionTag(id), "source": source.traceLabel,
        ])
        cancelLibrarySSHPrewarm()
        closePreparedTransport(for: id)
        closePreparedTransports(
            forServerID: currentSession.target.server.id,
            excludingWorkspaceID: id
        )
        guard let session = VoiceMuxActiveSessionCollection.runtimeReplacementSession(
            workspaceID: id,
            source: source,
            in: activeSessions
        ) else {
            logger.log(.error, .reconnect, "reconnect.failed", [
                "session": VoiceMuxReconnectLog.sessionTag(id), "source": source.traceLabel,
            ], error: ReconnectError.sessionNotOpen)
            state = .library
            return
        }
        prepareTmuxTransport(for: session.target, reason: .reconnect)
        keepLastScreen(of: currentSession, reconnectingFrom: source)
        replaceTerminalRuntime(for: session)
        VoiceMuxActiveSessionCollection.replaceRuntime(with: session, in: &activeSessions)
        state = .terminal(id)
        applyCurrentAppLifecyclePhase(to: session)
        GhosttyRuntimeTrace.flowEvent(
            sessionReconnectFlowID(id),
            event: "model.reconnect.recreated",
            fields: [
                "instanceID": session.instanceID.uuidString,
                "source": source.traceLabel,
                "workspaceID": id.uuidString,
            ]
        )
    }

    /// Why a reconnect didn't start.
    enum ReconnectError: LocalizedError {
        /// The session isn't open any more.
        case sessionNotOpen

        var errorDescription: String? { "The session to reconnect isn't open." }
    }

    /// A session that was on screen keeps its last screen while it reconnects: the previous terminal itself, its
    /// connection shut, so it can still be scrolled, or a picture of it when there is no terminal to keep. A
    /// restart opens a new, empty
    /// session, and a session that never drew has nothing to keep. A reconnect that follows another keeps the
    /// screen the first one took.
    private func keepLastScreen(
        of session: ActiveTerminalSession,
        reconnectingFrom source: TerminalReconnectSource
    ) {
        let carryover = reconnectCarryover(for: session.id)
        // A wait for an earlier reconnect's window to fit, or its veil, ends with this reconnect.
        carryover.fitWait += 1
        carryover.isAwaitingFit = false
        carryover.isFitVeiled = false
        let decision = Self.lastScreenDecision(
            runtimeState: session.runtimeState,
            source: source,
            hasFrozenFrame: carryover.hasFrozenFrame
        )
        var fields = [
            ("session", VoiceMuxReconnectLog.sessionTag(session.id)),
            ("source", source.traceLabel),
            ("state", session.runtimeState.traceLabel),
            ("decision", "\(decision)"),
        ]
        switch decision {
        case .discard:
            // A restart's new, empty session has no use for the old screen, what was typed for it or where it was
            // panned.
            carryover.thaw()
            _ = carryover.takeHeldInput()
            carryover.horizontalPan.reset()
        case .keep:
            fields.append(("kept", carryover.liveTerminal != nil ? "live" : carryover.hasFrozenFrame ? "snapshot" : "nothing"))
        case .freeze:
            // The terminal itself, still scrollable, when there is one to keep; otherwise a picture of it.
            if let kept = terminalRuntimes.first(where: { $0.key.workspaceID == session.id })?
                .value.keepScreenForReconnect() {
                carryover.keep(live: kept)
                fields.append(("kept", "live"))
            } else {
                fields.append(("kept", carryover.freeze().rawValue))
            }
        }
        reconnectLog.record("lastScreen", fields)
    }

    enum LastScreenDecision: Equatable {
        case discard
        case keep
        case freeze
    }

    static func lastScreenDecision(
        runtimeState: TerminalRuntimeState,
        source: TerminalReconnectSource,
        hasFrozenFrame: Bool
    ) -> LastScreenDecision {
        guard source != .restart else { return .discard }
        guard !hasFrozenFrame else { return .keep }
        let wasOnScreen = switch runtimeState {
        case .connected: true
        case .disconnected: source.isAutomatic
        case .connecting, .reconnecting: false
        }
        return wasOnScreen ? .freeze : .keep
    }

    /// The reconnected session's new screen has drawn its panes, so the last screen it kept gives way to it and
    /// what was typed meanwhile is offered. Until then the last screen stays, even once connected, so the user
    /// never sees an empty, opening screen, and keys keep going to the held input.
    /// A pinch to resize text on `id`'s terminal: it starts at the size the terminal draws at, and the terminal draws
    /// each whole-point size the pinch reaches (`TerminalSettings.pinchedFontSize`) with no resize. At the end the
    /// size is saved as the terminal's own (`TerminalSettings.pinchedFontSize`), which resizes the window once;
    /// Settings' Font size and the app's text stay as they are.
    func handleTerminalTextPinch(_ id: SavedWorkspace.ID, _ pinch: GhosttyTextPinch) {
        guard let session = VoiceMuxActiveSessionCollection.session(id, in: activeSessions),
              let runtime = terminalRuntimes[TerminalRuntimeAttemptKey(session: session)]
        else {
            textPinch = nil
            return
        }
        switch pinch {
        case .changed(let scale):
            if textPinch?.id != id {
                let drawn = runtime.drawnTerminalFontSize ?? TerminalSettings.defaultExplicitFontSize
                let start = TerminalSettings.pinchedFontSize(from: drawn, scale: 1)
                textPinch = (id, start, start)
            }
            guard let current = textPinch else { return }
            let size = TerminalSettings.pinchedFontSize(from: current.start, scale: scale)
            guard size != current.shown else { return }
            do {
                try runtime.previewTerminalFontSize(size)
            } catch {
                VoiceMuxLog.error(.settings, "textPinch.previewFailed", error: error)
                return
            }
            textPinch = (id, current.start, size)
            Haptic.selection()
        case .ended:
            guard let current = textPinch, current.id == id else { return }
            textPinch = nil
            guard current.shown != current.start else {
                do {
                    try runtime.previewTerminalFontSize(nil)
                } catch {
                    VoiceMuxLog.error(.settings, "textPinch.restoreFailed", error: error)
                }
                return
            }
            Task {
                await updateTerminalSettings { $0.pinchedFontSize = current.shown }
                // A size that wasn't saved isn't kept: the terminal goes back to the saved size, which tmux has.
                guard terminalSettingsSaveFailed else { return }
                do {
                    try runtime.previewTerminalFontSize(nil)
                } catch {
                    VoiceMuxLog.error(.settings, "textPinch.restoreFailed", error: error)
                }
            }
        }
    }

    func handleReconnectedScreenDrawn(_ id: SavedWorkspace.ID) {
        if reconnectCarryovers[id]?.hasFrozenFrame == true {
            reconnectLog.record("screenDrawn", [("session", VoiceMuxReconnectLog.sessionTag(id))])
        }
        guard !carryKeptScrollPositions(id) else { return }
        thawLastScreenOnceFitted(id, reason: "screen_drawn")
    }

    /// The last screen gives way, but while another client holds the reconnected window wider than this one it
    /// stays until the window is back at this client's width and drawn there (`TmuxScreenFit`), so the user never
    /// sees it fitted small and redrawing. Past `TmuxScreenFit.limit` it gives way regardless, under a veil
    /// that says the window is still being fitted.
    private func thawLastScreenOnceFitted(_ id: SavedWorkspace.ID, reason: String) {
        guard let carryover = reconnectCarryovers[id], carryover.hasFrozenFrame,
              let session = VoiceMuxActiveSessionCollection.session(id, in: activeSessions),
              let runtime = terminalRuntimes[TerminalRuntimeAttemptKey(session: session)]
        else {
            thawLastScreen(id, reason: reason)
            offerHeldInputIfSelected(id)
            return
        }
        carryover.fitWait += 1
        let wait = carryover.fitWait
        let pending = runtime.whenFitted { [weak self] in self?.finishAwaitingFit(id, wait: wait, timedOut: false) }
        // Only a window another client holds wider is waited for; a reconnect at this client's width gives way at
        // once, as it always has.
        guard pending == .wide else {
            thawLastScreen(id, reason: reason)
            offerHeldInputIfSelected(id)
            return
        }
        carryover.isAwaitingFit = true
        carryover.fadeOutOnThaw()
        reconnectLog.record("fitHeld", [("session", VoiceMuxReconnectLog.sessionTag(id)), ("reason", "wide")])
        VoiceMuxLog.info(.reconnect, "fit.held", ["reason": "wide"])
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: TmuxScreenFit.limit)
            self?.finishAwaitingFit(id, wait: wait, timedOut: true)
        }
    }

    /// The reconnected window fits, or the wait for it ran out: the last screen gives way. Run out, a veil stays
    /// over the window until it fits, or `TmuxScreenFit.veilLimit` passes.
    private func finishAwaitingFit(_ id: SavedWorkspace.ID, wait: Int, timedOut: Bool) {
        guard let carryover = reconnectCarryovers[id], carryover.fitWait == wait, carryover.isAwaitingFit else { return }
        carryover.isAwaitingFit = false
        if timedOut {
            let runtime = VoiceMuxActiveSessionCollection.session(id, in: activeSessions)
                .flatMap { terminalRuntimes[TerminalRuntimeAttemptKey(session: $0)] }
            let pending = runtime?.whenFitted { [weak self] in self?.endFitVeil(id, wait: wait, reason: "fitted") }
            let field = pending?.rawValue ?? "none"
            reconnectLog.record("fitTimeout", [("session", VoiceMuxReconnectLog.sessionTag(id)), ("reason", field)])
            VoiceMuxLog.info(.reconnect, "fit.timeout", ["reason": field])
            if pending != nil {
                carryover.isFitVeiled = true
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: TmuxScreenFit.veilLimit)
                    self?.endFitVeil(id, wait: wait, reason: "limit")
                }
            }
        } else {
            VoiceMuxLog.info(.reconnect, "fit.released", ["reason": "fitted"])
        }
        thawLastScreen(id, reason: timedOut ? "fit_timeout" : "fitted")
        offerHeldInputIfSelected(id)
    }

    /// The veil over a window still being fitted goes: it fits now, or it has been there long enough.
    private func endFitVeil(_ id: SavedWorkspace.ID, wait: Int, reason: String) {
        guard let carryover = reconnectCarryovers[id], carryover.fitWait == wait, carryover.isFitVeiled else { return }
        carryover.isFitVeiled = false
        VoiceMuxLog.info(.reconnect, "fit.veilEnded", ["reason": reason])
    }

    /// The new screen opens where the user had scrolled the kept terminal, in the same pass that drops the kept
    /// one, so it never shows the bottom first. Panes at the bottom, or no longer there, stay at the bottom.
    /// Returns true when a pane's place isn't settled yet (its history comes late, or its rows were found but are
    /// still moving): the kept one then stays until they are back and still for the stable window, or the hold on
    /// them ends (`GhosttyManagedSurface.heldAnchorLimit` at most), so the user never sees other lines first and
    /// then a jump.
    private func carryKeptScrollPositions(_ id: SavedWorkspace.ID) -> Bool {
        guard let carryover = reconnectCarryovers[id], let kept = carryover.liveTerminal else { return false }
        let positions = kept.scrollPositions()
        VoiceMuxLog.info(.reconnect, "anchor.carried", [
            "panes": positions.count,
            "scrolled": positions.values.filter { $0.position != .bottom }.count,
        ])
        guard let session = VoiceMuxActiveSessionCollection.session(id, in: activeSessions),
              let runtime = terminalRuntimes[TerminalRuntimeAttemptKey(session: session)] else { return false }
        let awaiting = runtime.restoreScrollPositions(positions) { [weak self] settlement in
            self?.finishAwaitingAnchor(id, settlement: settlement)
        }
        guard awaiting else { return false }
        VoiceMuxLog.info(.reconnect, "anchor.awaiting", ["session": VoiceMuxReconnectLog.sessionTag(id)])
        carryover.isAwaitingAnchor = true
        Task { @MainActor [weak self] in
            // Past the hold's own limit and a last stable window, in case no change comes to end it.
            try? await Task.sleep(
                for: GhosttyManagedSurface.heldAnchorLimit + GhosttyManagedSurface.heldAnchorStableWindow
                    + .milliseconds(250)
            )
            self?.finishAwaitingAnchor(id, settlement: .released("limit"))
        }
        return true
    }

    /// The reconnected panes have their rows on screen, or stopped waiting for them: the kept screen gives way.
    private func finishAwaitingAnchor(_ id: SavedWorkspace.ID, settlement: GhosttyManagedSurface.AnchorSettlement) {
        guard let carryover = reconnectCarryovers[id], carryover.isAwaitingAnchor else { return }
        carryover.isAwaitingAnchor = false
        let reason = switch settlement {
        case .found: "anchor_found"
        case .released(let why): "anchor_\(why)"
        }
        thawLastScreenOnceFitted(id, reason: reason)
    }

    /// What was typed while a session reconnected goes to the composer, which every session shares, only
    /// while that session is on screen, connected and drawn; otherwise it waits for the session to be shown.
    private func offerHeldInputIfSelected(_ id: SavedWorkspace.ID) {
        guard state == .terminal(id),
              let session = VoiceMuxActiveSessionCollection.session(id, in: activeSessions),
              session.runtimeState == .connected,
              let carryover = reconnectCarryovers[id],
              !carryover.hasFrozenFrame,
              !carryover.heldInput.isEmpty else {
            return
        }
        composer.offerHeldInput(carryover.takeHeldInput())
    }

    func trustHostKeyAndReconnect(_ id: SavedWorkspace.ID) {
        guard let session = VoiceMuxActiveSessionCollection.session(id, in: activeSessions),
              let challenge = session.runtimeState.disconnectedReason?.hostKeyChallenge else {
            return
        }

        do {
            try dependencies.trustedHostStore.trustHostKey(challenge)
            reconnectActiveSession(id, source: .manualButton)
        } catch {
            transitionToFailed(error)
        }
    }

    @discardableResult
    /// A server that couldn't be reached while the phone had no usable network: the reason says so, for the
    /// panel to name the network rather than the server.
    static func markingOffline(_ update: TerminalRuntimeStateUpdate, isNetworkUsable: Bool) -> TerminalRuntimeStateUpdate {
        guard !isNetworkUsable, case .disconnected(var reason) = update.state, reason.kind == .serverUnreachable,
              !reason.isOffline else { return update }
        reason.isOffline = true
        return TerminalRuntimeStateUpdate(
            workspaceID: update.workspaceID, instanceID: update.instanceID, state: .disconnected(reason),
            source: update.source
        )
    }

    /// The network is usable again after a change: the session on screen, if it lost its connection or couldn't
    /// reach its server, reconnects now rather than waiting for a tap.
    func networkBecameUsable() {
        guard connectionSetup == nil, case .terminal(let id) = state,
              let session = VoiceMuxActiveSessionCollection.session(id, in: activeSessions),
              let reason = session.runtimeState.disconnectedReason, reason.allowsForegroundReconnect else { return }
        VoiceMuxLog.info(.reconnect, "network.back", [
            "session": VoiceMuxReconnectLog.sessionTag(id), "was": "\(reason.kind)", "offline": reason.isOffline,
        ])
        reconnectActiveSession(id, source: .pathChange)
    }

    func handleTerminalRuntimeStateUpdate(
        _ update: TerminalRuntimeStateUpdate
    ) -> ActiveSessionRuntimeTransitionOutcome {
        let update = Self.markingOffline(update, isNetworkUsable: networkPathObserver.isUsable)
        let outcome = VoiceMuxActiveSessionCollection.applyRuntimeStateUpdate(
            update,
            to: &activeSessions,
            requestedReconnectSource: automaticReconnectSource(for: update)
        )
        traceTerminalRuntimeStateUpdate(update, outcome: outcome)
        logTerminalRuntimeStateUpdate(update, outcome: outcome)
        switch outcome {
        case .applied(.connected),
             .automaticReconnectStarted(_, .connected),
             .automaticReconnectSkipped(_, .connected):
            if let session = VoiceMuxActiveSessionCollection.session(
                update.workspaceID,
                in: activeSessions
            ) {
                // The last screen stays until the new screen draws (`handleReconnectedScreenDrawn`). What was
                // typed while offline then goes to the composer, to be sent only if the user sends it.
                offerHeldInputIfSelected(session.id)
                // Only a tmux session has a viewport to claim.
                if case .tmux(let model)? = terminalRuntimes[TerminalRuntimeAttemptKey(session: session)] {
                    claimActiveTmuxViewportIfSelectedAndActive(model, for: session)
                }
                let serverID = session.target.server.id
                let backend = session.target.workspace.backend
                var discovery = sessionDiscovery(for: serverID)
                let previousPhase = discovery[backend].phase
                discovery[backend] = discovery[backend]
                    .confirmingExistingSession(named: session.target.workspace.sessionName)
                sessionDiscoveries[serverID] = discovery
                if previousPhase == .failed || discovery.hasIdleBackend {
                    refreshSessions(for: serverID)
                }
            }
        case .applied(.disconnected(let reason)) where reason.kind == .sessionEnded:
            // The server's list no longer has it.
            if let session = VoiceMuxActiveSessionCollection.session(update.workspaceID, in: activeSessions) {
                refreshSessions(for: session.target.server.id)
            }
        case .missingSession, .staleInstance, .applied,
             .automaticReconnectStarted, .automaticReconnectSkipped:
            break
        }
        // A session that settles failed, with no retry coming, drops its last screen under the error panel. What
        // was typed stays, for a manual reconnect to offer. In the background a retry is still to come: returning
        // to the foreground tries again, and that retry shows the last screen under its pill.
        switch outcome {
        case .applied(.disconnected(let reason)), .automaticReconnectSkipped(_, .disconnected(let reason)):
            let foregroundRetryComing = currentAppLifecyclePhase != .active && reason.allowsForegroundReconnect
            if !foregroundRetryComing {
                thawLastScreen(update.workspaceID, reason: "settled_failure")
            }
        default:
            break
        }
        switch outcome {
        case .automaticReconnectStarted(.foreground, _):
            foregroundReconnectOwed.remove(update.workspaceID)
        case .applied(.connected), .automaticReconnectStarted(_, .connected), .automaticReconnectSkipped(_, .connected):
            // Back and connected in the foreground: nothing is owed. Connected in the background, the return is
            // still to come.
            if currentAppLifecyclePhase == .active {
                foregroundReconnectOwed.remove(update.workspaceID)
            }
        default:
            break
        }
        if case .automaticReconnectStarted(let source, _) = outcome {
            reconnectActiveSession(update.workspaceID, source: source)
        }
        return outcome
    }

    func handleAppLifecyclePhase(_ phase: GhosttyAppLifecyclePhase) {
        if phase != currentAppLifecyclePhase {
            reconnectLog.record("phase", [("phase", "\(phase)")])
            VoiceMuxLog.info(.app, "lifecycle.phase", [
                "phase": "\(phase)", "sessions": activeSessions.count,
                "footprint_mb": VoiceMuxSystemConditionLog.footprintMegabytes(),
            ])
        }
        currentAppLifecyclePhase = phase
        if phase == .background {
            // The app may not come back: what was logged, and the draft being written, reach the disk now.
            VoiceMuxLog.flush()
            composerDrafts?.flush()
            hasBeenInBackground = true
            foregroundReconnectOwed = Set(activeSessions.map(\.id))
            for index in activeSessions.indices {
                activeSessions[index].allowForegroundReconnect()
            }
            cancelAllSessionRefreshes()
            endTextAgentConversation(reason: "App went to the background")
            // The audio background mode keeps the app running for voice, so dictation would keep recording.
            Task { [composer] in await composer.finishDictation() }
        }
        // A connection can die silently while the app is suspended (the network changed, a router dropped it), and
        // a tmux session would otherwise find out only when TCP gives up, minutes later. Offline, the check waits
        // for the network to come back (the path observer runs it then).
        if phase == .active, hasBeenInBackground, networkPathObserver.isUsable {
            hasBeenInBackground = false
            let dependencies = dependencies
            Task { await dependencies.checkSSHConnections(reason: "foreground") }
        }
        // Going to the background cancels discovery, leaving a server's first check undone; it resumes on return.
        if phase == .active {
            for server in library.servers where sessionDiscovery(for: server.id).hasIdleBackend {
                refreshSessions(for: server.id)
            }
        }
        let runtimes = Array(terminalRuntimes.values)
        for runtime in runtimes {
            runtime.handleAppLifecyclePhase(phase)
        }
        for carryover in reconnectCarryovers.values {
            carryover.liveTerminal?.setAppActive(phase == .active)
        }

        guard phase == .active,
              connectionSetup == nil,
              case .terminal(let selectedID) = state,
              let session = VoiceMuxActiveSessionCollection.session(
                  selectedID,
                  in: activeSessions
              ),
              case .tmux(let model)? = terminalRuntimes[TerminalRuntimeAttemptKey(session: session)]
        else { return }
        model.terminalScreenAdapter.reclaimActiveTmuxViewport()
    }

    private func claimActiveTmuxViewportIfSelectedAndActive(
        _ model: TmuxScreenModel,
        for session: ActiveTerminalSession
    ) {
        guard currentAppLifecyclePhase == .active,
              connectionSetup == nil,
              state == .terminal(session.id)
        else { return }
        model.terminalScreenAdapter.claimActiveTmuxViewportIfNeeded()
    }

    func disconnectActiveSession(_ id: SavedWorkspace.ID) {
        // Fallback selection follows the order users see in the switcher
        // and library, not internal activation order.
        let displayedIndex = VoiceMuxActiveSessionCollection.sortedForDisplay(activeSessions)
            .firstIndex { $0.id == id }
        closePreparedTransport(for: id)
        stopTerminalRuntimes(workspaceID: id)
        VoiceMuxActiveSessionCollection.removeWorkspace(id, from: &activeSessions)
        thawLastScreen(id, reason: "session_closed")
        reconnectCarryovers.removeValue(forKey: id)

        guard case .terminal(let selectedID) = state, selectedID == id else {
            return
        }

        let remaining = VoiceMuxActiveSessionCollection.sortedForDisplay(activeSessions)
        if let displayedIndex, !remaining.isEmpty {
            state = .terminal(remaining[min(displayedIndex, remaining.count - 1)].id)
            return
        }

        state = .library
        scheduleLibrarySSHPrewarm(snapshot: library)
    }

    func deleteServer(_ id: SavedServer.ID) async {
        do {
            let deletedServer = library.server(id: id)
            invalidateSessionRefresh(for: id)
            try await dependencies.profileRepository.deleteServer(id: id)
            try dependencies.trustedHostStore.deleteIdentity(for: id)
            var snapshot = try await dependencies.profileRepository.loadSnapshot()
            if let identityID = deletedServer?.identityID,
               !snapshot.servers.contains(where: { $0.identityID == identityID }) {
                if let identity = library.identity(id: identityID) ?? snapshot.identity(id: identityID) {
                    try await dependencies.credentialStore.deleteCredential(
                        identityID: identity.id
                    )
                }
                try await dependencies.profileRepository.deleteIdentity(id: identityID)
                snapshot = try await dependencies.profileRepository.loadSnapshot()
            }
            VoiceMuxLog.info(.settings, "server.deleted", [
                "server": deletedServer?.displayName ?? "unknown",
                "live_sessions": activeSessions.filter { $0.target.server.id == id }.count,
            ])
            closePreparedTransports(forServerID: id)
            dependencies.closeIdleSSHConnections(forServerID: id)
            stopTerminalRuntimes(serverID: id)
            VoiceMuxActiveSessionCollection.removeServer(id, from: &activeSessions)
            updateLibrary(snapshot)
            // After the library drops the server, so no read of its options can cache them again.
            await writeTmuxConfigCache { await $0.delete(serverID: id) }.value
            KittyImageDiskCache.shared.dropServer(id)
            composerDrafts?.dropServer(id)
            state = .library
            scheduleLibrarySSHPrewarm(snapshot: library)
        } catch {
            VoiceMuxLog.error(.settings, "server.deleteFailed", error: error)
            transitionToFailed(error)
        }
    }

    func deleteWorkspace(_ id: SavedWorkspace.ID) async {
        do {
            VoiceMuxLog.info(.settings, "session.deleted", [
                "session": library.workspace(id: id)?.sessionName ?? "unknown",
            ])
            try await dependencies.profileRepository.deleteWorkspace(id: id)
            closePreparedTransport(for: id)
            stopTerminalRuntimes(workspaceID: id)
            VoiceMuxActiveSessionCollection.removeWorkspace(id, from: &activeSessions)
            updateLibrary(try await dependencies.profileRepository.loadSnapshot())
            state = .library
            scheduleLibrarySSHPrewarm(snapshot: library)
        } catch {
            transitionToFailed(error)
        }
    }

    /// Edits this device's settings. A setting a server's tmux options can set that the edit changes becomes this
    /// device's override, or the server's value would go on winning over the user's choice.
    func updateTerminalSettings(_ mutation: (inout TerminalSettings) -> Void) async {
        var updated = terminalSettings
        mutation(&updated)
        updated.overriddenKeys.formUnion(updated.differingKeys(from: terminalSettings))
        await saveDeviceTerminalSettings(updated)
    }

    /// Edits the settings on screen and pins what the edit changed on this device, so it wins on every server.
    func setTerminalSettingOverride(_ mutation: (inout TerminalSettings) -> Void) async {
        await setTerminalSettingOverride(serverID: settingsServerID, mutation)
    }

    /// Edits the settings of `serverID`'s sessions, as Settings shows them, and pins what the edit changed on this
    /// device, so it wins on every server.
    func setTerminalSettingOverride(serverID: UUID?, _ mutation: (inout TerminalSettings) -> Void) async {
        let before = effectiveTerminalSettings(serverID: serverID)
        var after = before
        mutation(&after)
        let changed = after.differingKeys(from: before)
        guard !changed.isEmpty else { return }
        var updated = terminalSettings
        for key in changed {
            updated.setValue(of: key, from: after)
        }
        updated.overriddenKeys.formUnion(changed)
        await saveDeviceTerminalSettings(updated)
    }

    /// Sets `key` on screen and pins it on this device even when the value is the one already in effect: picking
    /// the server's own value keeps it when the server's tmux config changes.
    func pinTerminalSetting(_ key: TerminalSettingKey, _ mutation: (inout TerminalSettings) -> Void) async {
        await pinTerminalSetting(key, serverID: settingsServerID, mutation)
    }

    /// Sets `key` as it is on `serverID`'s sessions and pins it on this device, as `pinTerminalSetting(_:_:)`.
    func pinTerminalSetting(
        _ key: TerminalSettingKey,
        serverID: UUID?,
        _ mutation: (inout TerminalSettings) -> Void
    ) async {
        var after = effectiveTerminalSettings(serverID: serverID)
        mutation(&after)
        var updated = terminalSettings
        updated.setValue(of: key, from: after)
        updated.overriddenKeys.insert(key)
        guard updated != terminalSettings else { return }
        await saveDeviceTerminalSettings(updated)
    }

    /// Lets `key` follow each server's tmux options again, then the built-in default.
    func clearTerminalSettingOverride(_ key: TerminalSettingKey) async {
        guard terminalSettings.overriddenKeys.contains(key) else { return }
        var updated = terminalSettings
        updated.overriddenKeys.remove(key)
        await saveDeviceTerminalSettings(updated)
    }

    /// The settings a session on `serverID` uses: this device's overrides, else the server's tmux options, else
    /// the built-in defaults. Nil, as in the library, has no tmux layer.
    func effectiveTerminalSettings(serverID: UUID?) -> TerminalSettings {
        resolvedTerminalSettings(serverID: serverID).settings
    }

    /// The settings the library shows and warms the renderer with: this device's overrides, else the defaults.
    var libraryTerminalSettings: TerminalSettings {
        effectiveTerminalSettings(serverID: nil)
    }

    /// The server of the session on screen; nil in the library.
    var settingsServerID: UUID? {
        guard case .terminal(let id) = state else { return nil }
        return VoiceMuxActiveSessionCollection.session(id, in: activeSessions)?.target.server.id
    }

    /// The settings of what is on screen: the shown session's, or the library's.
    var onScreenTerminalSettings: TerminalSettings {
        effectiveTerminalSettings(serverID: settingsServerID)
    }

    /// The server of the session last on screen, which stays after going back to the library; nil once that
    /// server is deleted or stops using its tmux config.
    var lastShownServerID: UUID? {
        guard let id = lastShownServerRecord, library.server(id: id)?.usesTmuxConfig == true else { return nil }
        return id
    }

    /// The servers whose tmux config Settings can show, in library order: each that uses its config and whose
    /// config, live or cached, sets something for VoiceMux.
    var tmuxInspectableServers: [SavedServer] {
        library.servers.filter { $0.usesTmuxConfig && tmuxConfigs[$0.id]?.hasOptions == true }
    }

    /// The server whose tmux config Settings shows when it opens: the session on screen's, else the one last
    /// shown, else the first it can show; nil when it can show none.
    var defaultTmuxInspectedServerID: UUID? {
        let inspectable = tmuxInspectableServers.map(\.id)
        let preferred = [settingsServerID, lastShownServerID].compactMap { $0 }
        return preferred.first(where: inspectable.contains) ?? inspectable.first
    }

    private func rememberShownServer() {
        guard let id = settingsServerID, id != lastShownServerRecord else { return }
        lastShownServerRecord = id
    }

    /// What is wrong with the server's tmux options: the ones refused when they were read, and the ones this
    /// device can't follow (a font that isn't on it).
    func tmuxConfigProblems(serverID: UUID) -> [TmuxConfigProblem] {
        guard let config = tmuxConfigs[serverID] else { return [] }
        return config.problems + resolvedTerminalSettings(serverID: serverID).problems
    }

    /// Where the value of `key` on `serverID`'s sessions comes from. A tmux font this iPhone doesn't have isn't the
    /// one in use, so it counts as the default.
    func terminalSettingSource(of key: TerminalSettingKey, serverID: UUID?) -> TerminalSettingSource {
        let source = TerminalSettingsResolver.source(
            of: key,
            device: terminalSettings,
            tmux: serverID.flatMap { tmuxConfigs[$0] }?.scalars
        )
        if source == .tmux, key == .font,
           resolvedTerminalSettings(serverID: serverID).problems.contains(where: { $0.option == "@voicemux-font" }) {
            return .builtIn
        }
        return source
    }

    /// The value `serverID`'s tmux config sets for `key`, in words, or nil when it sets none.
    func tmuxValueDescription(of key: TerminalSettingKey, serverID: UUID?) -> String? {
        TerminalSettingsResolver.tmuxValueDescription(of: key, tmux: serverID.flatMap { tmuxConfigs[$0] }?.scalars)
    }

    /// Whether the value `serverID`'s tmux config sets for `key` can't be used here: a font this iPhone doesn't
    /// have. Settings doesn't offer it back, as following it would show the default.
    func tmuxValueIsMissing(of key: TerminalSettingKey, serverID: UUID?) -> Bool {
        guard key == .font, let family = serverID.flatMap({ tmuxConfigs[$0] })?.scalars.fontFamily else { return false }
        return TerminalSettingsResolver.isMissing(family, importedFonts: terminalSettings.importedFonts)
    }

    private func resolvedTerminalSettings(
        serverID: UUID?
    ) -> (settings: TerminalSettings, problems: [TmuxConfigProblem]) {
        TerminalSettingsResolver.resolve(
            device: terminalSettings,
            tmux: serverID.flatMap { tmuxConfigs[$0] }?.scalars,
            builtIn: .builtInDefault(zoomMultipane: dependencies.defaultZoomMultipaneWindows)
        )
    }

    /// Haptics and the app's typeface follow the settings on screen.
    private func followOnScreenTerminalSettings() {
        let settings = onScreenTerminalSettings
        Haptic.follow(settings)
        VoiceMuxFont.setChoice(settings.font)
    }

    private func saveDeviceTerminalSettings(_ proposed: TerminalSettings) async {
        var updated = proposed
        // Settings' Font size, set or given back to the default or the server, wins over a pinch's size.
        if updated.fontSize != terminalSettings.fontSize
            || updated.overriddenKeys.contains(.fontSize) != terminalSettings.overriddenKeys.contains(.fontSize) {
            updated.pinchedFontSize = nil
        }
        if !updated.pinchResizesText { updated.pinchedFontSize = nil }
        do {
            try await dependencies.settingsRepository.saveSettings(updated)
        } catch {
            VoiceMuxLog.error(.settings, "terminalSettings.saveFailed", error: error)
            terminalSettingsSaveFailed = true
            return
        }

        terminalSettingsSaveFailed = false
        terminalSettings = updated
        dependencies.applyHostKeyPolicy(allowInsecureRSA: updated.allowInsecureRSAHostKeys)
        applyTerminalSettingsToActiveSessions()
    }

    func dismissTerminalSettingsSaveFailure() {
        terminalSettingsSaveFailed = false
    }

    func makeTransport(for target: SessionTarget) -> any TmuxControlTransport {
        preparedTransportCoordinator.claimOrCreateTransport(for: target)
    }

    /// Gives each session on `serverID` (every session when nil) its server's effective settings.
    private func applyTerminalSettingsToActiveSessions(onServer serverID: SavedServer.ID? = nil) {
        VoiceMuxActiveSessionCollection.refreshTerminalSettings(in: &activeSessions, onServer: serverID) { server in
            effectiveTerminalSettings(serverID: server.id)
        }

        for session in activeSessions where serverID == nil || session.target.server.id == serverID {
            let key = TerminalRuntimeAttemptKey(session: session)
            guard let runtime = terminalRuntimes[key] else { continue }
            do {
                try runtime.applyTerminalSettings(session.target.terminalSettings)
            } catch {
                VoiceMuxLog.error(.settings, "terminalSettings.applyFailed", error: error)
            }
        }
    }

    /// A runtime's target is fixed when it's made, so a disconnected one is replaced to take the
    /// server's new profile.
    private func refreshDisconnectedTerminalRuntimes(serverID: SavedServer.ID) {
        for session in activeSessions where session.target.server.id == serverID {
            let key = TerminalRuntimeAttemptKey(session: session)
            guard terminalRuntimes[key]?.isDisconnected == true else { continue }
            replaceTerminalRuntime(for: session)
            applyCurrentAppLifecyclePhase(to: session)
        }
    }

    func terminalRuntime(for session: ActiveTerminalSession) -> TerminalRuntime {
        let key = TerminalRuntimeAttemptKey(session: session)
        guard let runtime = terminalRuntimes[key] else {
            preconditionFailure("Missing terminal runtime for active runtime attempt")
        }
        return runtime
    }

    func hasTerminalRuntime(for session: ActiveTerminalSession) -> Bool {
        terminalRuntimes[TerminalRuntimeAttemptKey(session: session)] != nil
    }

    private func closePreparedTransport(for workspaceID: SavedWorkspace.ID) {
        preparedTransportCoordinator.remove(workspaceID: workspaceID)
    }

    private func closePreparedTransports(forServerID serverID: SavedServer.ID) {
        closePreparedTransports(forServerID: serverID, excludingWorkspaceID: nil)
    }

    private func closePreparedTransports(
        forServerID serverID: SavedServer.ID,
        excludingWorkspaceID: SavedWorkspace.ID?
    ) {
        preparedTransportCoordinator.remove(
            serverID: serverID,
            excludingWorkspaceID: excludingWorkspaceID
        )
    }

    private func activate(
        server: SavedServer,
        workspace: SavedWorkspace,
        sshAuth: ResolvedSSHAuth,
        opening: SessionOpening = .attach
    ) {
        let flow = sessionOpenFlowID(workspace.id)
        GhosttyRuntimeTrace.flowEvent(
            flow,
            event: "model.activate.begin",
            fields: [
                "server": server.displayName,
                "session": workspace.sessionName,
                "workspaceID": workspace.id.uuidString,
            ]
        )
        cancelLibrarySSHPrewarm()
        closePreparedTransports(forServerID: server.id, excludingWorkspaceID: workspace.id)
        var target = target(server: server, workspace: workspace, sshAuth: sshAuth)
        target.opening = opening
        let activeSession = ActiveTerminalSession(target: target)
        prepareTmuxTransport(for: target, reason: .activation)
        replaceTerminalRuntime(for: activeSession)
        VoiceMuxActiveSessionCollection.upsertActivatedSession(
            activeSession,
            in: &activeSessions
        )

        state = .terminal(workspace.id)
        applyCurrentAppLifecyclePhase(to: activeSession)
        GhosttyRuntimeTrace.flowEvent(
            flow,
            event: "model.activate.end",
            fields: [
                "activeSessions": "\(activeSessions.count)",
                "workspaceID": workspace.id.uuidString,
            ]
        )
    }

    /// Turns a saved server's tmux config on or off, as Edit Server's switch does, without its other fields.
    func setUsesTmuxConfig(_ isOn: Bool, forServer id: SavedServer.ID) async throws {
        guard var server = library.server(id: id) else { throw SavedServerLookupError.notFound }
        guard server.usesTmuxConfig != isOn else { return }
        server.usesTmuxConfig = isOn
        try await dependencies.profileRepository.saveServer(server)
        VoiceMuxLog.info(.settings, "server.usesTmuxConfig", ["on": isOn])
        updateLibrary(try await dependencies.profileRepository.loadSnapshot())
    }

    /// Runs `command` on a saved server over SSH with its saved credentials, as discovery connects, sending
    /// `stdin`. The command and its output are the caller's to keep out of the logs.
    func runSSHCommand(
        onServer id: SavedServer.ID, command: String, stdin: Data?
    ) async throws -> VoiceMuxSSHExecResult {
        guard let server = library.server(id: id) else { throw SavedServerLookupError.notFound }
        let sshAuth = try await resolveSSHAuth(for: server)
        let target = target(server: server, workspace: SavedWorkspace(serverID: server.id, sessionName: ""), sshAuth: sshAuth)
        return try await dependencies.runSSHCommand(for: target, command: command, stdin: stdin)
    }

    private func resolveSSHAuth(for server: SavedServer) async throws -> ResolvedSSHAuth {
        do {
            let auth = try await SSHAuthResolver(
                credentialStore: dependencies.credentialStore
            ).resolve(server: server, in: library)
            let method = switch auth.credential {
            case .password: "password"
            case .privateKey: "privateKey"
            case .none: "none"
            }
            logger.log(.info, .ssh, "auth.resolved", ["server_id": server.id.uuidString, "method": method])
            return auth
        } catch {
            logger.log(.error, .ssh, "auth.resolveFailed", ["server_id": server.id.uuidString], error: error)
            throw error
        }
    }

    private func resolvedSSHAuth(
        from draft: ValidatedTmuxServerDraft,
        identityCredential: SSHIdentityCredentialPair
    ) throws -> ResolvedSSHAuth {
        switch identityCredential.credential {
        case .some(.password(let password)):
            return .password(
                username: draft.username,
                password: password,
                identityID: identityCredential.identity.id,
                displayLabel: identityCredential.identity.name
            )
        case .some(.privateKey(let credential)):
            return try .privateKey(
                username: draft.username,
                credential: credential,
                identityID: identityCredential.identity.id,
                displayLabel: identityCredential.identity.name
            )
        case .none:
            return .none(
                username: draft.username,
                identityID: identityCredential.identity.id,
                displayLabel: identityCredential.identity.name
            )
        }
    }

    private static func newServerVerificationMessage(for error: any Error) -> String {
        if let tailscaleCheckError = error as? TailscaleSSHCheckError {
            return tailscaleCheckError.localizedDescription
        }
        if let deviceKeyError = error as? SecureEnclaveSSHError {
            return deviceKeyError.localizedDescription
        }

        let reason = GhosttyTerminalDisconnectReasonClassifier.transportStartFailure(error)
        switch reason.kind {
        case .serverUnreachable:
            return "VoiceMux could not reach the server. Check the address, port, network, or VPN."
        case .authentication:
            return "The server rejected these credentials. Check the user and authentication details."
        case .backendUnavailable:
            return reason.message
        case .hostKey:
            return "VoiceMux could not verify the SSH host key."
        case .verificationExpired, .sessionEnded, .transportIO, .profile, .remoteExit, .runtime, .userClosed,
             .unknown:
            return error.localizedDescription
        }
    }

    private struct SSHIdentityCredentialPair {
        let identity: SSHIdentity
        let credential: SSHCredential?
    }

    private func makeIdentityCredentialPair(
        from draft: ValidatedTmuxServerDraft
    ) throws -> SSHIdentityCredentialPair {
        switch draft.credential {
        case .password(let password):
            let identity = SSHIdentity(
                name: draft.displayName,
                authenticationKind: .password
            )
            return SSHIdentityCredentialPair(
                identity: identity,
                credential: .password(password)
            )

        case .privateKey(let credential):
            let inspection = try credential.inspect()
            let identity = SSHIdentity(
                name: draft.displayName,
                authenticationKind: .privateKey,
                publicFingerprint: inspection.publicFingerprint
            )
            return SSHIdentityCredentialPair(
                identity: identity,
                credential: .privateKey(credential)
            )

        case .none:
            let identity = SSHIdentity(
                name: draft.displayName,
                authenticationKind: .none
            )
            return SSHIdentityCredentialPair(
                identity: identity,
                credential: nil
            )
        }
    }

    private func makeUpdatedIdentityCredentialPair(
        from draft: ValidatedTmuxServerDraft,
        existingIdentity: SSHIdentity
    ) throws -> SSHIdentityCredentialPair {
        switch draft.credential {
        case .password(let password):
            let identity = SSHIdentity(
                id: existingIdentity.id,
                name: draft.displayName,
                authenticationKind: .password
            )
            return SSHIdentityCredentialPair(
                identity: identity,
                credential: .password(password)
            )

        case .privateKey(let credential):
            let inspection = try credential.inspect()
            let identity = SSHIdentity(
                id: existingIdentity.id,
                name: draft.displayName,
                authenticationKind: .privateKey,
                publicFingerprint: inspection.publicFingerprint
            )
            return SSHIdentityCredentialPair(
                identity: identity,
                credential: .privateKey(credential)
            )

        case .none:
            let identity = SSHIdentity(
                id: existingIdentity.id,
                name: draft.displayName,
                authenticationKind: .none
            )
            return SSHIdentityCredentialPair(
                identity: identity,
                credential: nil
            )
        }
    }

    private func privateKeyValidation(from error: Error) -> TmuxConnectionDraftValidation {
        var validation = TmuxConnectionDraftValidation.empty
        if let error = error as? SSHPrivateKeyInspectionError {
            validation.privateKey = error.localizedDescription
        } else {
            validation.privateKey = "Private key could not be read."
        }
        return validation
    }

    private func loadDraftIdentityCredential(
        for server: SavedServer
    ) async throws -> (SSHIdentity, SSHCredential?) {
        guard let identity = library.identity(id: server.identityID) else {
            throw SSHAuthResolverError.missingIdentity(server.identityID)
        }
        if identity.authenticationKind == .none {
            return (identity, nil)
        }
        guard let credential = try await dependencies.credentialStore.loadCredential(
            identityID: identity.id
        ) else {
            // The saved key isn't on this device, as a key made on another one isn't: the form opens without
            // it, to add one.
            return (identity, nil)
        }
        guard identity.authenticationKind == credential.authenticationKind else {
            throw SSHAuthResolverError.credentialKindMismatch(
                identityID: identity.id,
                expected: identity.authenticationKind,
                actual: credential.authenticationKind
            )
        }
        return (identity, credential)
    }

    private func replaceCredential(
        _ credential: SSHCredential?,
        identityID: SSHIdentity.ID
    ) async throws {
        if let credential {
            try await dependencies.credentialStore.saveCredential(
                credential,
                identityID: identityID
            )
        } else {
            try await dependencies.credentialStore.deleteCredential(identityID: identityID)
        }
    }

    private func cleanupCreatedCredential(
        _ identity: SSHIdentity,
        savedCredential: Bool
    ) async {
        if savedCredential {
            do {
                try await dependencies.credentialStore.deleteCredential(identityID: identity.id)
            } catch {
                VoiceMuxLog.warning(.settings, "credential.cleanupFailed", error: error)
            }
        }
    }

    private func restoreCredential(
        _ credential: SSHCredential?,
        identityID: SSHIdentity.ID
    ) async {
        do {
            if let credential {
                try await dependencies.credentialStore.saveCredential(
                    credential,
                    identityID: identityID
                )
            } else {
                try await dependencies.credentialStore.deleteCredential(identityID: identityID)
            }
        } catch {
            VoiceMuxLog.error(.settings, "credential.restoreFailed", error: error)
        }
    }

    private func restoreIdentity(_ identity: SSHIdentity) async {
        do {
            try await dependencies.profileRepository.saveIdentity(identity)
        } catch {
            VoiceMuxLog.error(.settings, "identity.restoreFailed", error: error)
        }
    }

    private func target(
        server: SavedServer,
        workspace: SavedWorkspace,
        sshAuth: ResolvedSSHAuth
    ) -> SessionTarget {
        SessionTarget(
            server: server,
            workspace: workspace,
            sshAuth: sshAuth,
            terminalSettings: effectiveTerminalSettings(serverID: server.id)
        )
    }

    /// The tmux version on a saved server, from where its last discovery found tmux; nil when that isn't known or
    /// `-V` says nothing VoiceMux reads. A failure is logged, never the version or the path.
    func tmuxVersion(for serverID: SavedServer.ID) async -> String? {
        guard let server = library.servers.first(where: { $0.id == serverID }),
              let executable = sessionDiscovery(for: serverID).tmux.executablePath
        else { return nil }
        do {
            let sshAuth = try await resolveSSHAuth(for: server)
            let versionTarget = target(
                server: server, workspace: SavedWorkspace(serverID: server.id, sessionName: ""), sshAuth: sshAuth
            )
            return try await dependencies.readTmuxVersion(for: versionTarget, executable: executable)
        } catch {
            VoiceMuxLog.warning(.ssh, "tmuxVersion.failed", [:], error: error)
            return nil
        }
    }

    /// Lists both backends' sessions over the server's SSH connection, each applied as it arrives, so a
    /// slow or missing backend doesn't hold back the other.
    private func performSessionRefresh(
        for server: SavedServer,
        refreshID: UUID
    ) async {
        defer { finishSessionRefresh(for: server.id, refreshID: refreshID) }

        let sshAuth: ResolvedSSHAuth
        do {
            sshAuth = try await resolveSSHAuth(for: server)
        } catch {
            guard isCurrentSessionRefresh(server, refreshID: refreshID) else { return }
            let isNetworkUsable = networkPathObserver.isUsable
            sessionDiscoveries[server.id] = sessionDiscovery(for: server.id).mapping {
                Self.applying(.failure(error), to: $0, backend: nil, configuredPath: nil, isNetworkUsable: isNetworkUsable)
            }
            return
        }
        guard isCurrentSessionRefresh(server, refreshID: refreshID) else { return }
        let discoveryTarget = target(
            server: server,
            workspace: SavedWorkspace(serverID: server.id, sessionName: ""),
            sshAuth: sshAuth
        )
        let dependencies = dependencies
        // Each child awaits before building its tuple: optimized Swift 6.3 and 6.4 builds return the wrong first
        // element from a tuple expression that contains the `await`.
        await withTaskGroup(of: (SessionBackend, Result<SessionListing, Error>).self) { group in
            var running = 0
            group.addTask {
                do {
                    let listing = try await dependencies.discoverTmuxSessions(for: discoveryTarget)
                    return (.tmux, .success(listing))
                } catch {
                    return (.tmux, .failure(error))
                }
            }
            running += 1
            for await (backend, result) in group {
                running -= 1
                guard isCurrentSessionRefresh(server, refreshID: refreshID) else { continue }
                if case .failure(let error) = result, Self.isDiscoveryFailure(error) {
                    VoiceMuxLog.error(.ssh, "discovery.failed", [
                        "server_id": server.id.uuidString, "backend": backend.rawValue,
                        "cause": error is RemoteProgramFailure
                            ? "program"
                            : "\(ServerCheckFailure(error).markingOffline(isNetworkUsable: networkPathObserver.isUsable))",
                    ], error: error)
                }
                var discovery = sessionDiscovery(for: server.id)
                discovery[backend] = Self.applying(
                    result,
                    to: discovery[backend],
                    backend: backend,
                    configuredPath: server.executablePath(for: backend),
                    isNetworkUsable: networkPathObserver.isUsable
                )
                // With the last result shown the refresh is done: a refresh asked for from it, as the trust its
                // host-key challenge asks for, runs rather than finding this one still going.
                if running == 0 { finishSessionRefresh(for: server.id, refreshID: refreshID) }
                sessionDiscoveries[server.id] = discovery
            }
        }
    }

    /// Discovery is auxiliary: a failure stays in the server's discovery state and never replaces the app
    /// route. `backend` is nil for a failure before either backend ran; `configuredPath` is the backend's
    /// path set in Edit Server, nil for Automatic.
    private static func applying(
        _ result: Result<SessionListing, Error>,
        to state: SessionDiscoveryState,
        backend: SessionBackend?,
        configuredPath: String?,
        isNetworkUsable: Bool
    ) -> SessionDiscoveryState {
        switch result {
        case .success(let listing):
            return state.finishingRefresh(with: SessionListing(
                executablePath: listing.executablePath,
                sessions: normalizedSessions(listing.sessions)
            ))
        case .failure(let error) where error is CancellationError:
            return state.cancellingRefresh()
        case .failure(SecureEnclaveSSHError.unavailableWhileLocked):
            // The key waits for the device to be unlocked: the check didn't run, as one cancelled didn't.
            return state.cancellingRefresh()
        case .failure(TrustedHostStoreError.hostKeyTrustRequired(let challenge)):
            return state.failingRefresh(hostKeyChallenge: challenge)
        case .failure(let error):
            return state.failingRefresh(
                problem: backend == nil ? nil : BackendProblem(discoveryError: error, path: configuredPath),
                failure: ServerCheckFailure(error).markingOffline(isNetworkUsable: isNetworkUsable)
            )
        }
    }

    /// A cancelled check, a locked device's key and a host key to review stop a discovery without failing it.
    private static func isDiscoveryFailure(_ error: any Error) -> Bool {
        if error is CancellationError || error is TrustedHostStoreError { return false }
        if case .unavailableWhileLocked? = error as? SecureEnclaveSSHError { return false }
        return true
    }

    private static func normalizedSessions(_ sessions: [DiscoveredSession]) -> [DiscoveredSession] {
        var seen = Set<String>()
        return sessions.filter { !$0.name.isEmpty && seen.insert($0.name).inserted }
    }

    private func isCurrentSessionRefresh(
        _ server: SavedServer,
        refreshID: UUID
    ) -> Bool {
        sessionRefreshes[server.id]?.id == refreshID
            && library.server(id: server.id) == server
    }

    private func finishSessionRefresh(
        for serverID: SavedServer.ID,
        refreshID: UUID
    ) {
        guard sessionRefreshes[serverID]?.id == refreshID else { return }
        sessionRefreshes.removeValue(forKey: serverID)
    }

    private func invalidateSessionRefresh(for serverID: SavedServer.ID) {
        sessionRefreshes.removeValue(forKey: serverID)?.task.cancel()
        sessionDiscoveries.removeValue(forKey: serverID)
    }

    private func cancelSessionRefreshForInteractiveConnection(
        serverID: SavedServer.ID
    ) {
        guard let refresh = sessionRefreshes.removeValue(forKey: serverID) else { return }
        refresh.task.cancel()
        sessionDiscoveries[serverID] = sessionDiscovery(for: serverID)
            .mapping { $0.cancellingRefresh() }
    }

    private func cancelAllSessionRefreshes() {
        let refreshes = sessionRefreshes
        sessionRefreshes.removeAll()
        for (serverID, refresh) in refreshes {
            refresh.task.cancel()
            sessionDiscoveries[serverID] = sessionDiscovery(for: serverID)
                .mapping { $0.cancellingRefresh() }
        }
    }

    private static func makeDefaultTerminalScreenModel(
        target: SessionTarget,
        sessionInstanceID: UUID,
        transportFactory: @escaping TmuxScreenModel.TransportFactory,
        onRuntimeStateChange: @escaping (TerminalRuntimeStateUpdate) -> Void,
        initialClientSize: TmuxSessionController.ClientSize?,
        kittyImageSource: TmuxSessionController?
    ) -> TmuxScreenModel {
        TmuxScreenModel(
            target: target,
            sessionInstanceID: sessionInstanceID,
            transportFactory: transportFactory,
            onRuntimeStateChange: onRuntimeStateChange,
            initialClientSize: initialClientSize,
            kittyImageSource: kittyImageSource
        )
    }

    private func replaceTerminalRuntime(for session: ActiveTerminalSession) {
        let previous = terminalRuntimes.first(where: {
            $0.key.workspaceID == session.id
        })?.value
        stopTerminalRuntimes(workspaceID: session.id, reason: .replacedByNewAttempt)
        let key = TerminalRuntimeAttemptKey(session: session)
        let onRuntimeStateChange: (TerminalRuntimeStateUpdate) -> Void = { [weak self] update in
            guard let self else { return }
            _ = self.handleTerminalRuntimeStateUpdate(update)
        }
        let runtime: TerminalRuntime
        switch session.target.workspace.backend {
        case .tmux:
            // Carry the previous attempt's viewport into the replacement so
            // it attaches already sized (captures land at this width).
            var carriedClientSize: TmuxSessionController.ClientSize?
            // Whether that size was for a split window, so the replacement keeps it until tmux's topology comes.
            var carriedWindowIsSplit: Bool?
            // tmux keeps no kitty image data, so the new client takes the images the previous one was sent. The
            // previous controller keeps its client for it past its own stop (`TmuxSessionController.takeKittyImages`).
            var kittyImageSource: TmuxSessionController?
            if case .tmux(let previousModel)? = previous {
                carriedClientSize = previousModel.carriedClientSize
                carriedWindowIsSplit = previousModel.clientSizePolicy?.isSplit
                kittyImageSource = previousModel.session?.controller
                if kittyImageSource == nil {
                    // Stopped before it was replaced, so its client and the kitty uploads in it are gone.
                    VoiceMuxLog.warning(.reconnect, "kittyImages.carrySkipped", ["reason": "no_source", "hops": 0])
                }
            }
            // A cold attach goes by how the window was last seen, as a reconnect goes by its old session's.
            carriedWindowIsSplit = carriedWindowIsSplit ?? windowSplitMemory.isSplit(workspaceID: session.id)
            let transportFactory: TmuxScreenModel.TransportFactory = { [preparedTransportCoordinator] target in
                preparedTransportCoordinator.claimOrCreateTransport(for: target)
            }
            let screen = terminalScreenModelFactory(
                session.target,
                session.instanceID,
                transportFactory,
                onRuntimeStateChange,
                carriedClientSize,
                kittyImageSource
            )
            screen.carriedWindowIsSplit = carriedWindowIsSplit
            let workspaceID = session.id
            screen.onShownWindowSplit = { [windowSplitMemory] isSplit in
                windowSplitMemory.remember(isSplit, workspaceID: workspaceID)
            }
            let serverID = session.target.server.id
            screen.onTmuxOptions = { [weak self] options in
                self?.receiveTmuxOptions(options, serverID: serverID)
            }
            screen.onSessionsChanged = { [weak self] in self?.tmuxSessionsChanged(serverID: serverID) }
            // From the start, not once the screen is drawn: a refusal that comes first would be lost.
            screen.onShellHistoryHookSupport = { [weak self] supported in
                self?.setShellHistoryHookSupport(supported, serverID: serverID)
            }
            // The toolbar draws from the focused pane's app, so the screen redraws when it changes.
            screen.onFocusedPaneAppChange = { [weak self] in self?.focusedPaneAppRevision &+= 1 }
            screen.applyPaneAppConfig(tmuxConfigs[serverID])
            screen.setUsesTmuxConfig((library.server(id: serverID) ?? session.target.server).usesTmuxConfig)
            runtime = .tmux(screen)
        }
        terminalRuntimes[key] = runtime
        runtime.setSelected(state == .terminal(session.id))
        refreshAgentContext()
    }

    private func applyCurrentAppLifecyclePhase(to session: ActiveTerminalSession) {
        if let currentAppLifecyclePhase {
            terminalRuntimes[TerminalRuntimeAttemptKey(session: session)]?
                .handleAppLifecyclePhase(currentAppLifecyclePhase)
        }
    }

    // MARK: - tmux config

    /// A session's monitor read its server's `@voicemux-*` options: they are cached and applied to that server's
    /// sessions. A server that opts out drops them and its cache.
    private func receiveTmuxOptions(_ options: [String: String], serverID: SavedServer.ID) {
        // A server deleted while its session read is gone; caching its options would bring its file back.
        guard let server = library.server(id: serverID) else { return }
        guard server.usesTmuxConfig else {
            forgetTmuxConfig(serverID: serverID, reason: .optedOut)
            return
        }
        let entry = TmuxConfigCacheEntry(options: options, readAt: Date())
        writeTmuxConfigCache { await $0.save(entry, serverID: serverID) }
        let config = TmuxVoiceMuxConfig.parse(options)
        logTmuxConfigApplied(config, optionCount: options.count, server: server, source: "live")
        setTmuxConfig(config, serverID: serverID)
        // Every live read reads the file again, so an edit to it is picked up when the options are.
        loadWordsFile(config.wordsFile, server: server, again: true)
    }

    /// Applies the server's cached options, so a session opens with them before its first read. A live read, or
    /// the server opting out, while the cache is read wins.
    private func loadCachedTmuxConfig(for server: SavedServer) async {
        guard server.usesTmuxConfig else {
            writeTmuxConfigCache { await $0.delete(serverID: server.id) }
            return
        }
        guard tmuxConfigs[server.id] == nil,
              let entry = await dependencies.tmuxConfigCache.load(serverID: server.id),
              tmuxConfigs[server.id] == nil,
              (library.server(id: server.id) ?? server).usesTmuxConfig
        else { return }
        let config = TmuxVoiceMuxConfig.parse(entry.options)
        logTmuxConfigApplied(config, optionCount: entry.options.count, server: server, source: "cache")
        setTmuxConfig(config, serverID: server.id)
        loadWordsFile(config.wordsFile, server: server, again: false)
    }

    /// Reads the server's words file over SFTP and gives its words to the composers. A file that is missing, too
    /// large or can't be read leaves its words out, and is logged. `again` reads a path already read.
    private func loadWordsFile(_ path: String?, server: SavedServer, again: Bool) {
        let serverID = server.id
        guard let path else {
            wordsFileLoads.removeValue(forKey: serverID)?.task.cancel()
            composerWords.setFileWords([], serverID: serverID)
            return
        }
        if !again, wordsFileLoads[serverID]?.path == path { return }
        wordsFileLoads[serverID]?.task.cancel()
        let task = Task { [weak self] in
            guard let words = await self?.readWordsFile(path, server: server),
                  let self, !Task.isCancelled, self.tmuxConfigs[serverID]?.wordsFile == path
            else { return }
            self.composerWords.setFileWords(words, serverID: serverID)
        }
        wordsFileLoads[serverID] = (path, task)
    }

    /// The words in the file, or nil if it can't be read. Never logs the words, nor the path.
    private func readWordsFile(_ path: String, server: SavedServer) async -> [String]? {
        do {
            let sshAuth = try await resolveSSHAuth(for: server)
            let fileTarget = target(
                server: server,
                workspace: SavedWorkspace(serverID: server.id, sessionName: ""),
                sshAuth: sshAuth
            )
            let data = try await dependencies.readServerFile(
                for: fileTarget,
                path: TmuxWordList.sftpPath(path),
                maximumByteCount: TmuxWordList.maxFileBytes
            )
            // A file saved with Windows line endings reads as one with newlines.
            let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
            let reading = TmuxWordList.read(text)
            logger.log(.info, .settings, "tmuxConfig.wordsFileRead", [
                "server_id": server.id.uuidString,
                "bytes": data.count,
                "words": reading.words.count,
                "problems": reading.problems.count,
                "codes": Set(reading.problems.map(\.code.rawValue)).sorted().joined(separator: ","),
            ])
            return reading.words
        } catch is CancellationError {
            return nil
        } catch {
            // A read given up for a newer one isn't a failure.
            if Task.isCancelled { return nil }
            logger.log(.error, .settings, "tmuxConfig.wordsFileFailed", [
                "server_id": server.id.uuidString,
            ], error: error)
            return []
        }
    }

    /// Logs a read being applied: counts, and each problem's code and option name. Never the options' values,
    /// nor the problems' messages, which quote them.
    private func logTmuxConfigApplied(
        _ config: TmuxVoiceMuxConfig,
        optionCount: Int,
        server: SavedServer,
        source: StaticString
    ) {
        logger.log(.info, .settings, "tmuxConfig.reloadApplied", [
            "server_id": server.id.uuidString,
            "options": optionCount,
            "problems": config.problems.count,
            "source": source,
        ])
        guard !config.problems.isEmpty else { return }
        logger.log(.info, .settings, "tmuxConfig.problems", [
            "server_id": server.id.uuidString,
            "count": config.problems.count,
            "codes": Set(config.problems.map(\.code.rawValue)).sorted().joined(separator: ","),
            "options": Set(config.problems.map(\.option)).sorted().joined(separator: ","),
            "source": source,
        ])
    }

    /// Drops the tmux config of each server that opted out or is gone, so its sessions fall back to this
    /// device's settings and the built-in defaults.
    private func forgetTmuxConfigsNoLongerUsed() {
        for serverID in Array(tmuxConfigs.keys) where library.server(id: serverID)?.usesTmuxConfig != true {
            forgetTmuxConfig(serverID: serverID, reason: library.server(id: serverID) == nil ? .deleted : .optedOut)
        }
    }

    /// A server whose tmux config is switched off stops reading and watching it in its open sessions; one
    /// switched back on reads it at once.
    private func applyTmuxConfigSwitches(since previous: ConnectionLibrarySnapshot) {
        for server in library.servers {
            guard let before = previous.server(id: server.id), before.usesTmuxConfig != server.usesTmuxConfig
            else { continue }
            for session in activeSessions where session.target.server.id == server.id {
                terminalRuntimes[TerminalRuntimeAttemptKey(session: session)]?.setUsesTmuxConfig(server.usesTmuxConfig)
            }
        }
    }

    private enum TmuxConfigForgetReason: String {
        case optedOut, deleted
    }

    private func forgetTmuxConfig(serverID: SavedServer.ID, reason: TmuxConfigForgetReason) {
        writeTmuxConfigCache { await $0.delete(serverID: serverID) }
        guard tmuxConfigs[serverID] != nil else { return }
        logger.log(.info, .settings, "tmuxConfig.forgotten", [
            "server_id": serverID.uuidString,
            "reason": reason.rawValue,
        ])
        setTmuxConfig(nil, serverID: serverID)
    }

    private func setTmuxConfig(_ config: TmuxVoiceMuxConfig?, serverID: SavedServer.ID) {
        guard tmuxConfigs[serverID] != config else { return }
        tmuxConfigs[serverID] = config
        composerWords.setConfig(config, serverID: serverID)
        if config?.wordsFile == nil {
            wordsFileLoads.removeValue(forKey: serverID)?.task.cancel()
        }
        applyTerminalSettingsToActiveSessions(onServer: serverID)
        for session in activeSessions where session.target.server.id == serverID {
            terminalRuntimes[TerminalRuntimeAttemptKey(session: session)]?.applyPaneAppConfig(config)
        }
    }

    @discardableResult
    private func writeTmuxConfigCache(
        _ write: @escaping @Sendable (any TmuxConfigCacheStore) async -> Void
    ) -> Task<Void, Never> {
        let previous = tmuxConfigCacheWrites
        let cache = dependencies.tmuxConfigCache
        let task = Task {
            await previous?.value
            await write(cache)
        }
        tmuxConfigCacheWrites = task
        return task
    }

    // MARK: - Agent

    /// Reads the agent's configuration again, after Settings saved it.
    func reloadAgentConfiguration() async {
        do {
            agentConfiguration = try await dependencies.agentCredentialStore.loadConfiguration()
        } catch {
            VoiceMuxLog.error(.agent, "configuration.loadFailed", error: error)
            agentConfiguration = nil
        }
    }

    /// Saves the agent's settings from Settings, then reads them back so the next conversation uses them.
    /// `.keep` re-saves the stored secret as it is; a failed read of it fails the save rather than dropping it.
    func saveAgentConfiguration(_ configuration: AgentConfiguration, secret: AgentSecretEdit) async throws {
        let appSecret: String?
        switch secret {
        case .keep: appSecret = try await dependencies.agentCredentialStore.appSecret()
        case .set(let text): appSecret = text
        case .clear: appSecret = nil
        }
        try await dependencies.agentCredentialStore.save(configuration, appSecret: appSecret)
        await reloadAgentConfiguration()
    }

    /// Removes the stored app secret and nothing else: the stored configuration is saved back as it is,
    /// whatever Settings has half-edited.
    func removeAgentSecret() async throws {
        let stored = try await dependencies.agentCredentialStore.loadConfiguration()
            ?? AgentConfiguration(agentID: "", tokenEndpoint: nil, voiceEnabled: true)
        try await saveAgentConfiguration(stored, secret: .clear)
    }

#if DEBUG
    /// Whether the ElevenLabs SDK widget stands in for VoiceMux's own agent UI. Developer reference only.
    static let useSDKWidgetDefaultsKey = "agent.debug.useSDKWidget"

    /// Starts from the stored setting, which a `-agent.debug.useSDKWidget YES` launch argument also sets.
    private(set) var usesSDKWidget = UserDefaults.standard.bool(forKey: VoiceMuxRootModel.useSDKWidgetDefaultsKey)

    /// Turning the widget on ends a live VoiceMux conversation, so two microphones are never open. The flag is
    /// set first: a VoiceMux launch that comes in while the conversation ends is then refused.
    func setUsesSDKWidget(_ enabled: Bool) async {
        guard enabled != usesSDKWidget else { return }
        UserDefaults.standard.set(enabled, forKey: Self.useSDKWidgetDefaultsKey)
        usesSDKWidget = enabled
        if enabled {
            widgetSessionCount += 1
            await agent.end(reason: "Switched to the SDK widget.")
        }
    }

    /// How many times the widget has been turned on; each time starts a new widget session.
    private var widgetSessionCount = 0

    /// The widget's session while it is on, `VoiceMuxToolRouter.noConversation` while it is off. A widget tool call
    /// is stamped with it on arrival and refused if the widget is turned off, or off and on again, before it runs.
    var agentWidgetSession: Int {
        usesSDKWidget ? widgetSessionCount : VoiceMuxToolRouter.noConversation
    }

    /// Routes the widget's tool calls through `router` under the widget's session.
    var agentWidgetToolBridge: AgentWidgetToolBridge {
        AgentWidgetToolBridge(router: router, conversation: { [weak self] in
            self?.agentWidgetSession ?? VoiceMuxToolRouter.noConversation
        })
    }

    struct AgentWidgetActiveError: LocalizedError {
        var errorDescription: String? { "The SDK widget is on. Turn it off in Settings to use the VoiceMux agent." }
    }

    /// The stored app secret, for the widget's token requests.
    func agentAppSecretForWidget() async -> String? {
        let secret = try? await dependencies.agentCredentialStore.appSecret()
        return (secret ?? "").isEmpty ? nil : secret
    }
#endif

    /// Whether an app secret is stored. Settings shows only that, never the secret.
    func hasStoredAgentSecret() async -> Bool {
        let secret = try? await dependencies.agentCredentialStore.appSecret()
        return !(secret ?? "").isEmpty
    }

    fileprivate func makeAgentTransport() throws -> any AgentTransport {
        guard let agentConfiguration, !agentConfiguration.agentID.isEmpty else {
            throw AgentConfigurationError.missingAgent
        }
        #if DEBUG
        // No path may start a VoiceMux conversation while the SDK widget stands in for it.
        guard !usesSDKWidget else { throw AgentWidgetActiveError() }
        #endif
        return dependencies.agentTransportFactory(agentConfiguration)
    }

    /// The open sessions for Export Logs, one line each: the server's name and host, the session, its state.
    /// The open sessions for Export Logs: each by its server's id, never the server's name, user or host.
    func logExportSessionLines() -> [String] {
        activeSessions.map { session in
            "server \(session.target.server.id.uuidString): \(session.target.workspace.sessionName), "
                + session.runtimeState.traceLabel
        }
    }

    /// The conversation's start hands it the context as dynamic variables; later updates are told from there.
    fileprivate func agentDynamicVariablesForStart() -> [String: String] {
        agentContextTold = agentContext
        return AgentContextBuilder.dynamicVariables(from: agentContext)
    }

    /// The saved shortcuts, for the agent's run_shortcut.
    func loadShortcuts() async throws -> [Shortcut] {
        try await dependencies.shortcutRepository.loadSnapshot().shortcuts
    }

    /// A voice conversation keeps going in the background; a text one ends and hides at once, so the dock
    /// does not flash its end line when the app comes back.
    private func endTextAgentConversation(reason: String) {
        guard agent.mode == .text, agent.phase == .live || agent.phase == .connecting else { return }
        agent.presentation = .hidden
        Task { [agent] in await agent.end(reason: reason) }
    }

    /// Recomputes `agentContext` from what the root shows and tells a live conversation what changed.
    private func refreshAgentContext() {
        let shown = shownTerminal()
        followAgentContext(of: shown?.runtime)
        // The highlights follow the session and window on screen, which the context follows too.
        agentHighlights.screenChanged()
        let snapshot = shown.map { Self.agentContext(session: $0.session, runtime: $0.runtime) } ?? .home
        guard snapshot != agentContext else { return }
        agentContext = snapshot
        if agent.phase == .live { tellAgentContext() }
    }

    /// Tells the conversation how `agentContext` differs from what it was last told. Updates go one at a
    /// time, in order.
    private func tellAgentContext() {
        guard let told = agentContextTold,
              let update = AgentContextBuilder.contextUpdate(from: told, to: agentContext)
        else { return }
        agentContextTold = agentContext
        let previous = agentContextPush
        let conversation = agent.conversation
        agentContextPush = Task { [agent] in
            await previous?.value
            // An update queued for a conversation that has since ended is not for the next one.
            guard agent.conversation == conversation else { return }
            await agent.pushContext(update)
        }
    }

    /// Tells `composerDrafts` which pane is on screen, and follows the shown runtime's tmux server and focused pane.
    private func refreshComposerDraftPane() {
        guard let composerDrafts else { return }
        let shown = shownTerminal()
        followComposerDraftPane(of: shown?.runtime)
        let key = shown.flatMap { Self.composerDraftKey(session: $0.session, runtime: $0.runtime) }
        composerDrafts.setKey(key, leftPaneIsGone: Self.composerDraftPaneIsGone(
            composerDrafts.currentKey, arriving: key, runtime: shown?.runtime
        ))
    }

    /// Whether the pane whose draft is in the composer has closed in the tmux server and session now shown.
    static func composerDraftPaneIsGone(
        _ previous: ComposerDraftKey?, arriving key: ComposerDraftKey?, runtime: TerminalRuntime?
    ) -> Bool {
        guard let previous, let key, previous != key,
              previous.serverID == key.serverID, previous.sessionName == key.sessionName,
              previous.tmuxServer == key.tmuxServer,
              case .tmux(let model)? = runtime, let topology = model.session?.topology
        else { return false }
        return !topology.panes.contains { $0.id == previous.pane }
    }

    private func followComposerDraftPane(of runtime: TerminalRuntime?) {
        let runtimeID: ObjectIdentifier? = switch runtime {
        case .tmux(let model)?: ObjectIdentifier(model)
        case nil: nil
        }
        guard runtimeID != composerDraftRuntimeID else { return }
        composerDraftRuntimeID = runtimeID
        let changes: AnyPublisher<Void, Never>? = switch runtime {
        case .tmux(let model)?:
            model.$session
                .map { session -> AnyPublisher<Void, Never> in
                    guard let session else { return Just(()).eraseToAnyPublisher() }
                    return session.$topology.map { _ in () }
                        .merge(with: session.$serverIdentity.map { _ in () })
                        .eraseToAnyPublisher()
                }
                .switchToLatest()
                .eraseToAnyPublisher()
        case nil:
            nil
        }
        // The publishers announce a change before it lands, so the pane is read on the next turn.
        composerDraftObservation = changes?
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.refreshComposerDraftPane() }
    }

    /// The focused pane of the shown session, once its tmux server and session are known; nil before, and for a
    /// session whose launch script couldn't say which tmux server it is (one it made itself, or an old tmux).
    static func composerDraftKey(session: ActiveTerminalSession, runtime: TerminalRuntime?) -> ComposerDraftKey? {
        guard case .tmux(let model)? = runtime,
              let tmux = model.session,
              let server = tmux.serverIdentity,
              let topology = tmux.topology,
              let pane = model.focusedPaneID
        else { return nil }
        return ComposerDraftKey(
            serverID: session.target.server.id, sessionName: topology.sessionName, tmuxServer: server, pane: pane
        )
    }

    /// The columns of the shown session's screen, before the terminal width widens them; nil with no session on
    /// screen, or before its screen is measured.
    var focusedScreenColumns: Int? {
        guard case .tmux(let model)? = shownTerminal()?.runtime else { return nil }
        return model.screenColumns
    }

    private func shownTerminal() -> (session: ActiveTerminalSession, runtime: TerminalRuntime?)? {
        guard case .terminal(let id) = state,
              let session = VoiceMuxActiveSessionCollection.session(id, in: activeSessions)
        else { return nil }
        return (session, terminalRuntimes[TerminalRuntimeAttemptKey(session: session)])
    }

    /// Follows the shown runtime's focused window and pane, so a move inside a session updates the context.
    private func followAgentContext(of runtime: TerminalRuntime?) {
        let runtimeID: ObjectIdentifier? = switch runtime {
        case .tmux(let model)?: ObjectIdentifier(model)
        case nil: nil
        }
        guard runtimeID != agentContextRuntimeID else { return }
        agentContextRuntimeID = runtimeID
        let changes: AnyPublisher<Void, Never>? = switch runtime {
        case .tmux(let model)?:
            model.$session
                .map { session -> AnyPublisher<Void, Never> in
                    guard let session else { return Just(()).eraseToAnyPublisher() }
                    return session.$topology.map { _ in () }.eraseToAnyPublisher()
                }
                .switchToLatest()
                .eraseToAnyPublisher()
        case nil:
            nil
        }
        // The publishers announce a change before it lands, so the context is read on the next turn.
        agentContextObservation = changes?
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.refreshAgentContext() }
    }

    private static func agentContext(session: ActiveTerminalSession, runtime: TerminalRuntime?) -> AgentContextSnapshot {
        var snapshot = AgentContextSnapshot(
            screen: "terminal",
            server: session.target.server.displayName,
            session: session.target.workspace.sessionName
        )
        switch runtime {
        case .tmux(let model)?:
            guard let topology = model.session?.topology else { break }
            snapshot.session = topology.sessionName
            guard let activeWindowID = topology.activeWindowID,
                  let window = topology.windows.first(where: { $0.id == activeWindowID })
            else { break }
            snapshot.window = window.name
            guard let paneID = window.activePaneID,
                  let pane = topology.panes.first(where: { $0.id == paneID })
            else { break }
            snapshot.pane = "%\(paneID)"
            snapshot.paneCommand = pane.currentCommand.isEmpty ? nil : pane.currentCommand
            snapshot.panePath = pane.currentPath.isEmpty ? nil : pane.currentPath
        case nil:
            break
        }
        return snapshot
    }

    /// The root shows the selected session, outside Home; another session and Home hide it, and the
    /// sheets over it don't.
    private func reconcileRuntimeSelection() {
        for session in activeSessions {
            terminalRuntimes[TerminalRuntimeAttemptKey(session: session)]?
                .setSelected(state == .terminal(session.id))
        }
    }

    private func stopTerminalRuntimes(
        workspaceID: SavedWorkspace.ID,
        reason: TerminalRuntimeStopReason = .sessionEnded
    ) {
        stopTerminalRuntimes(reason: reason) { key, _ in
            key.workspaceID == workspaceID
        }
    }

    private func stopTerminalRuntimes(serverID: SavedServer.ID) {
        stopTerminalRuntimes { key, _ in
            return activeSessions.contains {
                $0.id == key.workspaceID && $0.target.server.id == serverID
            }
        }
    }

    private func stopAllTerminalRuntimes() {
        stopTerminalRuntimes { _, _ in true }
    }

    private func stopTerminalRuntimes(
        reason: TerminalRuntimeStopReason = .sessionEnded,
        where shouldStop: (TerminalRuntimeAttemptKey, TerminalRuntime) -> Bool
    ) {
        let removed = terminalRuntimes.filter(shouldStop)
        for key in removed.keys {
            terminalRuntimes[key] = nil
        }
        // A session that ends takes its kept terminal with it. A new attempt leaves it to the reconnect.
        if reason == .sessionEnded {
            for key in removed.keys {
                thawLastScreen(key.workspaceID, reason: "session_ended")
            }
        }
        for runtime in removed.values {
            // Teardown ordering (surface unregister/free before terminal
            // release, link before controller) is owned by the model; the
            // task retains it until shutdown completes.
            Task { await runtime.stop(reason) }
        }
    }

    private func transitionToFailed(_ error: any Error) {
        VoiceMuxLog.error(.app, "failed", ["sessions": activeSessions.count], error: error)
        finishSetupSession(currentSetupID)
        stopAllTerminalRuntimes()
        activeSessions.removeAll()
        state = .failed(String(describing: error))
    }

    private func automaticReconnectSource(
        for update: TerminalRuntimeStateUpdate
    ) -> TerminalReconnectSource? {
        guard connectionSetup == nil,
              case .terminal(let selectedID) = state,
              selectedID == update.workspaceID else {
            return nil
        }
        guard let reason = update.state.disconnectedReason else { return nil }

        switch update.source {
        case .foreground:
            return reason.allowsForegroundReconnect ? .foreground : nil
        case .runtime:
            let own: TerminalReconnectSource? = reason.allowsAutomaticReconnect
                ? .afterRuntimeDisconnect(reason)
                : nil
            let attempted = VoiceMuxActiveSessionCollection.session(update.workspaceID, in: activeSessions)?
                .automaticReconnectAttemptedSources ?? []
            if let own, !attempted.contains(own) { return own }
            // A retry that was still connecting when the app came back, failing now: the foreground retry it
            // missed.
            if currentAppLifecyclePhase == .active,
               foregroundReconnectOwed.contains(update.workspaceID),
               reason.allowsForegroundReconnect,
               !attempted.contains(.foreground) {
                return .foreground
            }
            return own
        case .readiness:
            return nil
        }
    }

    /// Drops a session's last screen, noting why when there was one.
    private func thawLastScreen(_ id: SavedWorkspace.ID, reason: String) {
        guard let carryover = reconnectCarryovers[id], carryover.hasFrozenFrame else { return }
        reconnectLog.record("thaw", [("session", VoiceMuxReconnectLog.sessionTag(id)), ("reason", reason)])
        carryover.thaw()
    }

    private func logTerminalRuntimeStateUpdate(
        _ update: TerminalRuntimeStateUpdate,
        outcome: ActiveSessionRuntimeTransitionOutcome
    ) {
        let outcomeLabel: String = switch outcome {
        case .missingSession: "missing_session"
        case .staleInstance: "stale"
        case .applied: "applied"
        case .automaticReconnectStarted(let source, _): "reconnect_started_\(source.traceLabel)"
        case .automaticReconnectSkipped(let source, _): "reconnect_skipped_\(source.traceLabel)"
        }
        // Readiness reports come with every redraw while connecting; only those that change the outcome matter.
        if update.source == .readiness, case .applied = outcome, update.state != .connected { return }
        reconnectLog.record("runtimeState", [
            ("session", VoiceMuxReconnectLog.sessionTag(update.workspaceID)),
            ("source", update.source.traceLabel),
            ("state", update.state.traceLabel),
            ("outcome", outcomeLabel),
            ("frame", reconnectCarryovers[update.workspaceID]?.hasFrozenFrame == true ? "kept" : "none"),
        ])
    }

    private func traceTerminalRuntimeStateUpdate(
        _ update: TerminalRuntimeStateUpdate,
        outcome: ActiveSessionRuntimeTransitionOutcome
    ) {
        switch outcome {
        case .missingSession:
            GhosttyRuntimeTrace.flowEventIfActive(
                sessionOpenFlowID(update.workspaceID),
                event: "model.runtimeState.missingSession",
                fields: ["instanceID": update.instanceID.uuidString]
            )
        case .staleInstance(let currentInstanceID, let staleInstanceID):
            GhosttyRuntimeTrace.flowEventIfActive(
                sessionOpenFlowID(update.workspaceID),
                event: "model.runtimeState.stale",
                fields: [
                    "currentInstanceID": currentInstanceID.uuidString,
                    "staleInstanceID": staleInstanceID.uuidString,
                ]
            )
        case .applied(let state),
             .automaticReconnectStarted(_, let state),
             .automaticReconnectSkipped(_, let state):
            var fields = [
                "instanceID": update.instanceID.uuidString,
                "source": update.source.traceLabel,
                "state": state.traceLabel,
                "workspaceID": update.workspaceID.uuidString,
            ]
            // Most kinds have the same words on the session's screen each time; this is what went wrong.
            if let reason = state.disconnectedReason {
                fields["reason"] = reason.message
            }
            GhosttyRuntimeTrace.flowEventIfActive(
                sessionOpenFlowID(update.workspaceID),
                event: "model.runtimeState.applied",
                fields: fields
            )
        }

        if case .automaticReconnectSkipped(let source, _) = outcome {
            GhosttyRuntimeTrace.flowEventIfActive(
                sessionReconnectFlowID(update.workspaceID),
                event: "model.reconnect.autoSkipped",
                fields: [
                    "reason": "already_attempted",
                    "source": source.traceLabel,
                    "workspaceID": update.workspaceID.uuidString,
                ]
            )
        }
    }

    private func prepareTmuxTransport(
        for target: SessionTarget,
        reason: VoiceMuxPreparedTransportPrepareReason
    ) {
        preparedTransportCoordinator.prepareTransport(for: target, reason: reason)
    }

    private func scheduleLibrarySSHPrewarm(snapshot: ConnectionLibrarySnapshot) {
        let activeServerIDs = VoiceMuxActiveSessionCollection.activeServerIDs(
            in: activeSessions
        )
        librarySSHPrewarmCoordinator.schedule(
            snapshot: snapshot,
            activeServerIDs: activeServerIDs,
            terminalSettings: effectiveTerminalSettingsProvider(for: snapshot.servers),
            currentContext: { [weak self] in
                guard let self else { return nil }
                return VoiceMuxLibrarySSHPrewarmCurrentContext(
                    snapshot: library,
                    isLibraryVisible: state == .library && connectionSetup == nil,
                    activeServerIDs: VoiceMuxActiveSessionCollection.activeServerIDs(
                        in: activeSessions
                    ),
                    terminalSettings: effectiveTerminalSettingsProvider(for: library.servers)
                )
            },
            onEligibleTarget: { [weak self] target in
                self?.prepareTmuxTransport(for: target, reason: .library)
            }
        )
    }

    /// Each server's effective settings as they are now, to read off the main actor.
    private func effectiveTerminalSettingsProvider(
        for servers: [SavedServer]
    ) -> VoiceMuxLibrarySSHPrewarmCoordinator.TerminalSettingsProvider {
        let byServer = Dictionary(
            servers.map { ($0.id, effectiveTerminalSettings(serverID: $0.id)) },
            uniquingKeysWith: { first, _ in first }
        )
        let fallback = effectiveTerminalSettings(serverID: nil)
        return { byServer[$0] ?? fallback }
    }

    private func cancelLibrarySSHPrewarm() {
        librarySSHPrewarmCoordinator.cancel()
    }

    private func sessionOpenFlowID(_ workspaceID: SavedWorkspace.ID) -> String {
        "session.open.\(workspaceID.uuidString)"
    }

    private func sessionShowFlowID(_ workspaceID: SavedWorkspace.ID) -> String {
        "session.show.\(workspaceID.uuidString)"
    }

    private func sessionReconnectFlowID(_ workspaceID: SavedWorkspace.ID) -> String {
        "session.reconnect.\(workspaceID.uuidString)"
    }
}

/// Lets the root model's `AgentSession` reach the model, which it is made before.
@MainActor
private final class AgentSessionSource {
    weak var model: VoiceMuxRootModel?

    func makeTransport() throws -> any AgentTransport {
        guard let model else { throw AgentConfigurationError.missingAgent }
        return try model.makeAgentTransport()
    }

    func dynamicVariables() -> [String: String] {
        model?.agentDynamicVariablesForStart() ?? AgentContextBuilder.dynamicVariables(from: .home)
    }
}

/// Lets the network path observer, made before the root model exists, reach it once it does.
@MainActor final class VoiceMuxNetworkPathRelay {
    weak var model: VoiceMuxRootModel?
}
