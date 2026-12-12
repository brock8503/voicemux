import Combine
import Foundation
import SwiftUI

@MainActor
@Observable
final class VoiceMuxRootModel {
    struct SessionRefresh {
        let id: UUID
        let task: Task<Void, Never>
    }

    private static let libraryPrewarmServerLimit = 3

    struct EditServerTrustSnapshot {
        let setupID: UUID
        let serverID: SavedServer.ID
        let identity: TrustedHostIdentity?
    }

    struct SetupAction: Equatable {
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
            /// Edit Server opened because the server's saved password or key is gone.
            case credentialMissing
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
    /// The settings the last save failed on, for Try Again.
    @ObservationIgnored var unsavedTerminalSettings: TerminalSettings?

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
    var tmuxConfigCacheWrites: Task<Void, Never>?

    /// The spelling words each server's tmux config gives the composers.
    let composerWords: TmuxComposerWords

    /// Whether each workspace's window was split when last seen, which a cold attach is sized by.
    let windowSplitMemory: TmuxWindowSplitMemory

    /// Each server's words file being read, by the path it was asked for.
    var wordsFileLoads: [UUID: (path: String, task: Task<Void, Never>)] = [:]

    private(set) var activeSessions: [ActiveTerminalSession] = [] {
        didSet {
            refreshAgentContext()
            refreshComposerDraftPane()
            rememberShownServer()
        }
    }

    /// The server of the session last on screen, in memory only; `lastShownServerID` reads it.
    var lastShownServerRecord: SavedServer.ID?

    private(set) var isSetupActionInProgress = false

    private(set) var sessionDiscoveries: [SavedServer.ID: ServerSessionDiscovery] = [:]

    /// The agent conversation, which outlives switching sessions and screens.
    let agent: AgentSession

    /// The message composer, shared by every session. Its dictation hands the microphone to the agent's voice.
    let composer: GhosttyComposerModel

    /// Keeps `composer`'s draft across launches for the pane on screen; nil when the dependencies keep no drafts.
    let composerDrafts: ComposerDraftPersistence?

    /// The runtime whose pane `composerDrafts` follows, and the subscription that follows it.
    var composerDraftRuntimeID: ObjectIdentifier?

    var composerDraftObservation: AnyCancellable?

    /// Hands the microphone between `composer`'s dictation and the agent's voice conversation.
    let agentAudio: AgentAudioCoordinator

    /// The agent's saved configuration, read at launch and again by `reloadAgentConfiguration()`.
    private(set) var agentConfiguration: AgentConfiguration?

    /// Where the user is, as the agent is told: at a conversation's start and, while one is live, on each change.
    private(set) var agentContext: AgentContextSnapshot = .home

    /// The runtime whose topology `agentContext` follows, and the subscription that follows it.
    var agentContextRuntimeID: ObjectIdentifier?

    var agentContextObservation: AnyCancellable?

    /// What the current conversation knows of `agentContext`: set at its start, advanced by each update.
    var agentContextTold: AgentContextSnapshot?

    /// The newest context update, which the next one waits for.
    var agentContextPush: Task<Void, Never>?

    private var agentPhaseObservation: AnyCancellable?

    /// The UI-test settings (`VOICEMUX_UI_TEST_AGENT_*`) the agent's router, policy and highlights read, from the
    /// dependencies; none in Release.
    var agentTestEnvironment: [String: String] {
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

    /// Counts the focused panes' app changes, which `focusedProfile(for:)` reads so its views follow them.
    var focusedPaneAppRevision = 0

    /// Each session's shell history, read ahead for the toolbar's history menu; kept across reconnects, whose
    /// tmux server and panes are the same. Each follows Settings' Shell History limit.
    var shellHistoryCaches: [SavedWorkspace.ID: ShellHistoryCache] = [:]

    /// The servers whose tmux can't run the shell history's prompt hook (before 3.2, which refuses the
    /// subscription it bumps): Settings doesn't offer to set it up for them.
    private(set) var shellHistoryHookUnsupportedServerIDs: Set<SavedServer.ID> = []

    /// Each session's last screen and held input across reconnects, which replace its screen.
    var reconnectCarryovers: [SavedWorkspace.ID: GhosttyReconnectCarryover] = [:]

    /// The pinch to resize text going on: its session, the size it started at, and the size it shows.
    private var textPinch: (id: SavedWorkspace.ID, start: Float32, shown: Float32)?

    let dependencies: VoiceMuxAppDependencies

    let preparedTransportCoordinator: VoiceMuxPreparedTransportCoordinator

    let librarySSHPrewarmCoordinator: VoiceMuxLibrarySSHPrewarmCoordinator

    let terminalScreenModelFactory: TerminalScreenModelFactory

    var terminalRuntimes: [TerminalRuntimeAttemptKey: TerminalRuntime] = [:]

    var currentAppLifecyclePhase: GhosttyAppLifecyclePhase?

    /// Set on going to the background, cleared by the connection check on return.
    var hasBeenInBackground = false

    /// Sessions that went to the background and have not had their foreground retry since. A retry started in
    /// the background can still be connecting when the app returns, so the runtime has no failure to report
    /// then; when it fails later, the foreground retry it is owed is made instead.
    var foregroundReconnectOwed: Set<SavedWorkspace.ID> = []

    /// What happened around reconnects, for Settings' "Copy reconnect log".
    let reconnectLog: VoiceMuxReconnectLog

    /// Where the tmux config's reloads are logged; tests read their own.
    let logger: VoiceMuxLogger

    let networkPathObserver: any VoiceMuxNetworkPathObserving

    var currentSetupID: UUID?

    var activeSetupAction: SetupAction?

    var editServerTrustSnapshot: EditServerTrustSnapshot?

    var sessionRefreshes: [SavedServer.ID: SessionRefresh] = [:]

    /// A refresh waiting out a burst of tmux saying the server's sessions changed (`tmuxSessionsChanged`).
    var sessionsChangedRefreshes: [SavedServer.ID: Task<Void, Never>] = [:]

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
            composerHistory: ComposerHistoryStore.shared, history: .keeping(dependencies.agentHistory)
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

#if DEBUG
    /// Starts from the stored setting, which a `-agent.debug.useSDKWidget YES` launch argument also sets.
    private(set) var usesSDKWidget = UserDefaults.standard.bool(forKey: VoiceMuxRootModel.useSDKWidgetDefaultsKey)

    /// How many times the widget has been turned on; each time starts a new widget session.
    var widgetSessionCount = 0
#endif
}

// The setters of the model's observed state. The state is private(set), so the model's extensions in other files
// change it only through these, and nothing outside the model assigns it.
extension VoiceMuxRootModel {
    func setState(_ state: State) {
        self.state = state
    }

    func setConnectionSetup(_ setup: ConnectionSetupState?) {
        connectionSetup = setup
    }

    func setConnectionSetupInWizard(_ inWizard: Bool) {
        isConnectionSetupInWizard = inWizard
    }

    func setSetupActionInProgress(_ inProgress: Bool) {
        isSetupActionInProgress = inProgress
    }

    func setLibrary(_ library: ConnectionLibrarySnapshot) {
        self.library = library
    }

    func setTerminalSettings(_ settings: TerminalSettings) {
        terminalSettings = settings
    }

    func setTerminalSettingsSaveFailed(_ failed: Bool) {
        terminalSettingsSaveFailed = failed
    }

    /// Sets one server's tmux config, or removes it for nil.
    func storeTmuxConfig(_ config: TmuxVoiceMuxConfig?, serverID: SavedServer.ID) {
        tmuxConfigs[serverID] = config
    }

    /// Sets one server's session discovery, or removes it for nil.
    func setSessionDiscovery(_ discovery: ServerSessionDiscovery?, for serverID: SavedServer.ID) {
        sessionDiscoveries[serverID] = discovery
    }

    /// Changes the active sessions in place, as one change that `activeSessions`' observers see once. `change`
    /// mustn't read `activeSessions` itself: it is held for the change.
    @discardableResult
    func updateActiveSessions<Result>(_ change: (inout [ActiveTerminalSession]) -> Result) -> Result {
        change(&activeSessions)
    }

    func setAgentConfiguration(_ configuration: AgentConfiguration?) {
        agentConfiguration = configuration
    }

    func setAgentContext(_ context: AgentContextSnapshot) {
        agentContext = context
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

    func setShellHistoryHookSupport(_ supported: Bool, serverID: SavedServer.ID) {
        if supported {
            shellHistoryHookUnsupportedServerIDs.remove(serverID)
        } else {
            shellHistoryHookUnsupportedServerIDs.insert(serverID)
        }
    }
#if DEBUG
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
#endif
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
