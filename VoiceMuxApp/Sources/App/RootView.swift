import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct RootView: View {
    private let dependencies: Result<VoiceMuxAppDependencies, Error>

    init(dependencies: Result<VoiceMuxAppDependencies, Error> = VoiceMuxAppDependencies.launch()) {
        self.dependencies = dependencies
    }

    var body: some View {
        // Stock views (Form rows, labels, toggles, pickers, field placeholders) take this face
        // unless they set their own.
        liveBody
            .font(VoiceMuxFont.body)
    }

    @ViewBuilder
    private var liveBody: some View {
        switch dependencies {
        case .success(let dependencies):
            VoiceMuxRootContentView(dependencies: dependencies)
        case .failure(let error):
            FailureView(message: String(describing: error))
        }
    }
}

private struct VoiceMuxRootContentView: View {
    @StateObject private var model: VoiceMuxRootModel
    @State private var shortcutStore: ShortcutStore
    @State private var tailscaleSSHCheckRequests: [TailscaleSSHCheckRequest]
    private let tailscaleSSHCheckEvents: AsyncStream<TailscaleSSHCheckEvent>

    init(dependencies: VoiceMuxAppDependencies) {
        _model = StateObject(wrappedValue: VoiceMuxRootModel(dependencies: dependencies))
        _shortcutStore = State(
            initialValue: ShortcutStore(repository: dependencies.shortcutRepository)
        )
        _tailscaleSSHCheckRequests = State(initialValue: [])
        tailscaleSSHCheckEvents = dependencies.tailscaleSSHCheckEvents
    }

    var body: some View {
        Group {
            switch model.state {
            case .loading:
                ProgressView("Loading VoiceMux")
                    .task {
                        async let modelLoad: Void = model.load()
                        async let shortcutLoad: Void = shortcutStore.load()
                        _ = await (modelLoad, shortcutLoad)
                    }

            case .library, .terminal:
                VoiceMuxWorkspaceShell(
                    model: model,
                    composer: model.composer,
                    shortcutStore: shortcutStore,
                    tailscaleSSHCheckRequest: currentTailscaleSSHCheckRequest
                )

            case .failed(let message):
                FailureView(message: message)
            }
        }
        // Shake to report attaches the same session lines Export Logs does.
        .onAppear { FeedbackReporter.sessionLines = { [model] in model.logExportSessionLines() } }
        // The toolbar's device additions name shortcuts, so the model follows the store's.
        .onReceive(shortcutStore.$snapshot.map(\.shortcuts).removeDuplicates()) { model.setDeviceShortcuts($0) }
        .onReceive(shortcutStore.$snapshot.map(\.tmuxHiddenKeys).removeDuplicates()) {
            model.setTmuxHiddenAliasKeys($0)
        }
        .task {
            for await event in tailscaleSSHCheckEvents {
                handleTailscaleSSHCheckEvent(event)
            }
        }
        // Up here, so Settings opened from Home or from a terminal can put a message into the composer.
        .environment(\.composerHistoryInsert, ComposerHistoryInsertAction { [composer = model.composer] text in
            composer.draft = composer.draft.isEmpty ? text : composer.draft + " " + text
            composer.open()
        })
#if DEBUG || VOICEMUX_LIVE_UI_TESTING
        .overlay(alignment: .topLeading) {
            if AgentDebugProbeModel.isActive {
                AgentDebugProbeView()
            }
        }
        .overlay(alignment: .topTrailing) {
            if SimulatedTmuxInputProbe.isActive {
                SimulatedTmuxInputProbeView()
            }
        }
#endif
    }

    private var currentTailscaleSSHCheckRequest: Binding<TailscaleSSHCheckRequest?> {
        Binding(
            get: { tailscaleSSHCheckRequests.first },
            set: { _ in }
        )
    }

    private func handleTailscaleSSHCheckEvent(_ event: TailscaleSSHCheckEvent) {
        switch event {
        case .presented(let request):
            if let index = tailscaleSSHCheckRequests.firstIndex(where: { $0.id == request.id }) {
                tailscaleSSHCheckRequests[index] = request
            } else {
                tailscaleSSHCheckRequests.append(request)
            }
        case .finished(let requestID):
            tailscaleSSHCheckRequests.removeAll { $0.id == requestID }
        }
    }
}

/// Hands the terminal what it outlines for the agent: `AgentHighlightModel.highlights`, the one source of
/// `\.agentHighlights`, which merges the request under review with the tool calls running or just run; the
/// action it runs out of sight, for the chip, with `jump` to go there; and the key of the shown window's tab.
private struct AgentHighlightSource: ViewModifier {
    @ObservedObject var model: AgentHighlightModel
    let jump: @MainActor (AgentOffscreenActivity) -> Void

    func body(content: Content) -> some View {
        content
            .environment(\.agentHighlights, model.highlights)
            .environment(\.agentOffscreenActivity, model.offscreenActivity)
            .environment(\.agentShownWindowKey, model.shownWindowKey)
            .environment(\.agentActivityJump, jump)
    }
}

/// A presentation of the shell's own that waits for the agent drawer to dock and go.
private enum DrawerHeldPresentation: Hashable {
    case tailscaleSSHCheck
    case settingsSaveFailure
}

/// The setup the connection setup sheet keeps showing while it closes, after
/// the model has let go of it. A reference, so keeping it current on every
/// draft change doesn't redraw the shell.
private final class LastConnectionSetup {
    var setup: VoiceMuxRootModel.ConnectionSetupState?
}

/// The setup sheet's discard question as SwiftUI last reported it, and whether an X waits for it to close. A
/// reference, so keeping it current doesn't redraw the shell.
private final class SetupDiscardQuestion {
    var wasShowing = false
    var asksAgainOnceClosed = false
}

private struct VoiceMuxWorkspaceShell: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var rootDynamicTypeSize

    /// What the terminal's effective font size depends on, so app text follows it.
    private var terminalFontSizeInputs: [String] {
        [
            model.onScreenTerminalSettings.fontSize.map { "\($0)" } ?? "default",
            "\(rootDynamicTypeSize)",
            model.onScreenTerminalSettings.font?.postScriptName ?? "default",
        ]
    }
    @ObservedObject var model: VoiceMuxRootModel
    let composer: GhosttyComposerModel
    let shortcutStore: ShortcutStore
    @Binding var tailscaleSSHCheckRequest: TailscaleSSHCheckRequest?
    @State private var retainedTerminalID: SavedWorkspace.ID?
    @State private var isSessionSwitcherPresented = false
    /// Settings over the terminal, from the navigation menu's Servers level.
    @State private var isTerminalSettingsPresented = false
    /// Settings opens at the agent's section: the drawer's set-up hint opened it.
    @State private var terminalSettingsOpensAtAgent = false
    /// The shell's presentations waiting for the agent drawer to dock and go, and the docking they wait on, which
    /// docks the drawer before the terminal or the shell presents anything of its own. Observed, so the shell's
    /// own presentations wait for the drawer's sheet to go.
    @StateObject private var drawerHolds = AgentDrawerHeldPresentations<DrawerHeldPresentation>(docking: AgentDrawerDocking())
    private var agentDrawerDocking: AgentDrawerDocking { drawerHolds.docking }
    /// Where the selected terminal screen shows the agent's sheet where it is.
    @State private var locationBridge = TerminalLocationBridge()
    @State private var presentedServerID: SavedServer.ID?
    @State private var connectionSetupSheetShowsServerSummary = true
    @State private var isConnectionSetupSheetPresented = false
    @State private var isConfirmingSetupDiscard = false
    @State private var setupDiscardQuestion = SetupDiscardQuestion()
    @State private var lastConnectionSetup = LastConnectionSetup()
    /// The first-run wizard, on a first launch.
    @State private var setupRun: SetupRun?
    @State private var hasCheckedFirstRun = false

    var body: some View {
        ZStack {
            activeTerminalLayer
            routeLayer
        }
        // Inside the app theme, which the wizard takes.
        .setupWizard($setupRun, context: setupContext, onOpenServer: { presentedServerID = $0 })
        .task { presentFirstRunIfNeeded() }
        .agentSettingsEnvironment(agentSettingsActions, developer: agentDeveloperActions)
        .voicemuxAppTheme(shownTerminalTheme)
        .onChange(of: shownTerminalTheme, initial: true) { _, theme in
            VoiceMuxAccent.theme = theme
        }
        .voicemuxAppFont()
        .keepsScreenOn(model.terminalSettings.keepsScreenOn)
        #if DEBUG
        .overlay(alignment: .topLeading) { ScreenAwakeTestMarker() }
        #endif
        .onChange(of: terminalFontSizeInputs, initial: true) { _, _ in
            VoiceMuxFontScale.shared.update(
                terminalFontSize: GhosttyTerminalAppearancePolicy.currentDeviceFontSize(settings: model.onScreenTerminalSettings)
            )
            VoiceMuxFontAppearance.apply()
        }
        .onAppear {
            model.handleAppLifecyclePhase(
                VoiceMuxAppLifecycleProjection(scenePhase: scenePhase).appLifecyclePhase
            )
        }
        .onChange(of: scenePhase) { _, newPhase in
            model.handleAppLifecyclePhase(
                VoiceMuxAppLifecycleProjection(scenePhase: newPhase).appLifecyclePhase
            )
        }
        .onChange(of: selectedTerminalID) { oldValue, newValue in
            guard let newValue else { return }
            retainedTerminalID = newValue
            // Home into a terminal (the agent's open_session, or a tapped row) with the drawer up: the
            // conversation docks there, so the terminal is in view.
            if oldValue == nil { agentDrawerDocking.dock() }
        }
        .onChange(of: model.activeTerminalScreenEntries.map(\.id)) { _, ids in
            guard !ids.isEmpty else {
                retainedTerminalID = nil
                return
            }

            if let retainedTerminalID, ids.contains(retainedTerminalID) {
                return
            }

            retainedTerminalID = ids[0]
        }
        .onChange(of: model.state) { _, state in
            switch state {
            case .library:
                isSessionSwitcherPresented = false
            case .terminal:
                presentedServerID = nil
            case .loading, .failed:
                isSessionSwitcherPresented = false
                presentedServerID = nil
            }
        }
        .tailscaleSSHCheckAlert(
            request: $tailscaleSSHCheckRequest,
            isActive: !isSessionSwitcherPresented && model.connectionSetup == nil
                && isClearOfDrawer(.tailscaleSSHCheck)
        )
        // An agent's tool can start a connection that needs the check while the drawer is up.
        .onChange(of: tailscaleSSHCheckRequest?.id, initial: true) { _, id in
            if id != nil { drawerHolds.hold(.tailscaleSSHCheck) } else { drawerHolds.withdraw(.tailscaleSSHCheck) }
        }
        .logsPresentation("sessions", isPresented: isSessionSwitcherPresented)
        .logsPresentation("terminal-settings", isPresented: isTerminalSettingsPresented)
        .logsPresentation("connection-setup", isPresented: isConnectionSetupSheetPresented)
        .sheet(
            isPresented: $isSessionSwitcherPresented,
            onDismiss: cancelSessionSetupIfNeeded
        ) {
            SessionSwitcherView(
                projection: SessionSwitcherProjection(
                    snapshot: model.library,
                    activeSessions: model.activeSessions,
                    discoveries: model.sessionDiscoveries,
                    selectedSessionID: selectedTerminalID
                ),
                servers: model.library.servers,
                currentServerID: selectedActiveSession?.target.server.id,
                onSelectActiveSession: model.showActiveSession,
                onResumeSession: { workspaceID in
                    traceSessionOpenTap(workspaceID)
                    Task { await model.connect(to: workspaceID) }
                },
                onResumeAvailableSession: { serverID, locator in
                    Task {
                        await model.connectToDiscoveredSession(locator, on: serverID)
                    }
                },
                onDisconnectSession: model.disconnectActiveSession,
                isCreatingSession: terminalNewSessionSetup != nil,
                onCreateSession: model.beginNewWorkspace,
                onCancelCreateSession: model.cancelSetup,
                newSessionContent: {
                    Group {
                        if let setup = terminalNewSessionSetup {
                            connectionSetupView(
                                setup,
                                showsServerSummaryForNewSession: true,
                                isClosing: false,
                                onSave: saveSessionFromTerminal
                            )
                        }
                    }
                },
                onRefresh: model.refreshSessions,
                discoveries: model.sessionDiscoveries
            )
            // A sheet doesn't see the theme set inside the view it is attached to; without this its rows fell
            // back to the system's colours.
            .voicemuxAppTheme(shownTerminalTheme)
            .voicemuxSheetPresentationBackground()
            .ghosttyTerminalChromePresentation(model.onScreenTerminalSettings.theme)
            .tailscaleSSHCheckAlert(
                request: $tailscaleSSHCheckRequest,
                isActive: true
            )
        }
        .sheet(isPresented: $isTerminalSettingsPresented, onDismiss: { terminalSettingsOpensAtAgent = false }) {
            NavigationStack {
                TerminalSettingsView(
                    model: model,
                    shortcutStore: shortcutStore,
                    opensAtAgent: terminalSettingsOpensAtAgent
                )
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { isTerminalSettingsPresented = false }
                                .accessibilityIdentifier("terminal.settings.done")
                        }
                    }
            }
            // The theme's accent, as the report sheet's Done and Markup's are, not the system's blue.
            .tint(VoiceMuxAccent.fill)
            // A sheet doesn't see the environment set inside the view it is attached to, so without this the
            // agent's section was missing from Settings opened from a terminal, and its rows took the system's
            // colours rather than the theme's.
            .agentSettingsEnvironment(agentSettingsActions, developer: agentDeveloperActions)
            .voicemuxAppTheme(shownTerminalTheme)
            .voicemuxSheetPresentationBackground()
            .ghosttyTerminalChromePresentation(model.onScreenTerminalSettings.theme)
        }
        .sheet(
            isPresented: $isConnectionSetupSheetPresented,
            onDismiss: {
                // Pulled down while the app still means to show it: cancel the setup, as the X does. When the session
                // switcher takes the setup over, the sheet isn't meant to show and the setup carries on there.
                if model.connectionSetup != nil, showsConnectionSetupSheet {
                    model.cancelSetup()
                }
                if model.connectionSetup == nil {
                    lastConnectionSetup.setup = nil
                }
                // A question belongs to the sheet it was asked in.
                setupDiscardQuestion = SetupDiscardQuestion()
            }
        ) {
            connectionSetupSheet
                .voicemuxAppTheme(shownTerminalTheme)
                .tailscaleSSHCheckAlert(
                    request: $tailscaleSSHCheckRequest,
                    isActive: true
                )
        }
        .onChange(of: model.connectionSetup, initial: true) { _, setup in
            if let setup {
                lastConnectionSetup.setup = setup
            }
        }
        .onChange(of: showsConnectionSetupSheet, initial: true) { _, shows in
            guard !shows else {
                // An agent's tool can need the setup (a server's sign-in to fix) while the drawer is up.
                agentDrawerDocking.presentAfterDocking {
                    isConnectionSetupSheetPresented = showsConnectionSetupSheet
                }
                return
            }
            // A closing sheet holding a password first redraws its secure fields
            // empty. SwiftUI drops content changes made in the update that
            // dismisses a sheet, so that one is dismissed on the next turn; a
            // sheet without one has nothing to redraw and goes at once.
            guard lastConnectionSetup.setup.map({ holdsSecretText($0.draft) }) ?? false else {
                isConnectionSetupSheetPresented = false
                return
            }
            DispatchQueue.main.async {
                isConnectionSetupSheetPresented = showsConnectionSetupSheet
            }
        }
        // An agent's tool can change the settings while the drawer is up.
        .onChange(of: model.terminalSettingsSaveFailed, initial: true) { _, failed in
            if failed { drawerHolds.hold(.settingsSaveFailure) } else { drawerHolds.withdraw(.settingsSaveFailure) }
        }
        .alert(
            "Settings Couldn’t Be Saved",
            isPresented: terminalSettingsSaveFailureIsPresented
        ) {
            Button("OK", role: .cancel) {
                model.dismissTerminalSettingsSaveFailure()
            }
        } message: {
            Text("Your previous settings are still in use. Try again.")
        }
    }

    /// Whether `presentation` may show: not held for the agent drawer, and the drawer's sheet not on screen.
    private func isClearOfDrawer(_ presentation: DrawerHeldPresentation) -> Bool {
        drawerHolds.isClear(presentation)
    }

    private var terminalSettingsSaveFailureIsPresented: Binding<Bool> {
        Binding(
            get: { model.terminalSettingsSaveFailed && isClearOfDrawer(.settingsSaveFailure) },
            set: { isPresented in
                guard !isPresented else { return }
                model.dismissTerminalSettingsSaveFailure()
            }
        )
    }

    private var showsConnectionSetupSheet: Bool {
        model.connectionSetup != nil && !isSessionSwitcherPresented
    }

    @ViewBuilder
    private var connectionSetupSheet: some View {
        if let setup = model.connectionSetup ?? lastConnectionSetup.setup {
            NavigationStack {
                connectionSetupView(
                    setup,
                    showsServerSummaryForNewSession: connectionSetupSheetShowsServerSummary,
                    isClosing: model.connectionSetup == nil,
                    onSave: saveConnectionSetupSheet
                )
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            closeConnectionSetup(setup)
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .accessibilityLabel("Cancel")
                        .accessibilityIdentifier("connection.cancel")
                        .disabled(model.isSetupActionInProgress)
                        // On the X, so iOS presents the question from the button that closes the sheet, for a
                        // refused pull too.
                        .alert(
                            "Discard Changes?",
                            isPresented: $isConfirmingSetupDiscard,
                            presenting: discardMessage(for: setup.mode)
                        ) { _ in
                            Button("Discard", role: .destructive) {
                                model.cancelSetup()
                            }
                            .accessibilityIdentifier("connection.discard")
                            Button("Keep Editing", role: .cancel) {}
                                .accessibilityIdentifier("connection.keep-editing")
                        } message: { message in
                            Text(message)
                        }
                    }
                }
            }
            .presentationDetents(presentationDetents(for: setup.mode))
            .presentationDragIndicator(.visible)
            // A pull closes the sheet as the X does, except while it's connecting, and asks first when something
            // has been entered in a server form. A sheet holding a password closes through the X's path even
            // untouched: that empties the password fields before the sheet goes, and closing with them filled makes
            // iOS offer to save them.
            .interactiveDismissDisabled(
                model.isSetupActionInProgress || asksBeforeDiscarding(setup) || holdsSecretText(setup.draft)
            )
            .onSheetDismissAttempt {
                guard !model.isSetupActionInProgress else { return }
                closeConnectionSetup(setup)
            }
            .onChange(of: isConfirmingSetupDiscard) { _, isAsking in
                setupDiscardQuestion.wasShowing = isAsking
                guard !isAsking, setupDiscardQuestion.asksAgainOnceClosed else { return }
                setupDiscardQuestion.asksAgainOnceClosed = false
                // SwiftUI finishes closing the last question later in this same update, and drops one asked before
                // then.
                DispatchQueue.main.async {
                    if let setup = model.connectionSetup, asksBeforeDiscarding(setup) {
                        isConfirmingSetupDiscard = true
                    }
                }
            }
            .voicemuxSheetPresentationBackground()
            .alert(
                setupSubmissionIssueTitle(setup.submissionIssue),
                isPresented: setupSubmissionIssueIsPresented(setup.submissionIssue),
                presenting: setup.submissionIssue
            ) { issue in
                setupSubmissionIssueActions(
                    issue,
                    setupSessionID: model.setupSessionID
                )
            } message: { issue in
                Text(setupSubmissionIssueMessage(issue))
            }
        }
    }

    /// What discarding loses, under the question's title, for the forms that ask first. A server form holds a host,
    /// a user and a key or password; a session form holds only a name, so it closes without asking.
    private func discardMessage(for mode: VoiceMuxRootModel.SetupMode) -> String? {
        switch mode {
        case .newServer:
            "The new server won't be saved."
        case .editServer:
            "Your changes to this server won't be saved."
        case .newWorkspace, .editWorkspace:
            nil
        }
    }

    /// Whether closing the setup asks first: something has been entered in a form that asks.
    private func asksBeforeDiscarding(_ setup: VoiceMuxRootModel.ConnectionSetupState) -> Bool {
        setup.hasChanges && discardMessage(for: setup.mode) != nil
    }

    private func holdsSecretText(_ draft: TmuxConnectionDraft) -> Bool {
        !draft.password.isEmpty || !draft.privateKeyPassphrase.isEmpty
    }

    /// The X, and a pull the sheet held: closes the setup, asking first when something has been entered in a server
    /// form. The keyboard goes with the sheet.
    private func closeConnectionSetup(_ setup: VoiceMuxRootModel.ConnectionSetupState) {
        guard !asksBeforeDiscarding(setup) else {
            askToDiscard()
            return
        }
        model.cancelSetup()
    }

    /// Shows the discard question at once, as iOS's own apps do. iOS reports a question closed only once its close
    /// animation has ended, and SwiftUI finishes closing it in the update after that; one asked before then is shown
    /// once it has.
    private func askToDiscard() {
        if isConfirmingSetupDiscard || setupDiscardQuestion.wasShowing {
            setupDiscardQuestion.asksAgainOnceClosed = true
        } else {
            isConfirmingSetupDiscard = true
        }
    }

    private func setupSubmissionIssueIsPresented(
        _ issue: VoiceMuxRootModel.ConnectionSetupState.SubmissionIssue?
    ) -> Binding<Bool> {
        Binding(
            get: {
                guard let issue else { return false }
                return model.connectionSetup?.submissionIssue == issue
            },
            set: { isPresented in
                guard !isPresented, let issue else { return }
                model.dismissSetupSubmissionIssue(issue)
            }
        )
    }

    private func setupSubmissionIssueTitle(
        _ issue: VoiceMuxRootModel.ConnectionSetupState.SubmissionIssue?
    ) -> String {
        switch issue {
        case .hostKeyTrustRequired:
            "Trust This Server?"
        case .verificationFailed, nil:
            "Couldn’t Add Server"
        case .saveFailed:
            "Server Wasn’t Saved"
        }
    }

    @ViewBuilder
    private func setupSubmissionIssueActions(
        _ issue: VoiceMuxRootModel.ConnectionSetupState.SubmissionIssue,
        setupSessionID: UUID?
    ) -> some View {
        switch issue {
        case .hostKeyTrustRequired(let challenge):
            Button("Cancel", role: .cancel) {
                model.dismissSetupSubmissionIssue(issue)
            }
            if challenge.receivedKeyFingerprint != nil {
                Button(challenge.kind == .changed ? "Update Trust" : "Trust Server") {
                    if model.trustNewServerHostKey(
                        challenge,
                        setupSessionID: setupSessionID
                    ) {
                        saveConnectionSetupSheet()
                    }
                }
            }
        case .verificationFailed, .saveFailed:
            Button("OK", role: .cancel) {
                model.dismissSetupSubmissionIssue(issue)
            }
        }
    }

    private func setupSubmissionIssueMessage(
        _ issue: VoiceMuxRootModel.ConnectionSetupState.SubmissionIssue
    ) -> String {
        switch issue {
        case .hostKeyTrustRequired(let challenge):
            sshHostKeyTrustMessage(for: challenge)
        case .verificationFailed(let message):
            message
        case .saveFailed:
            "Your details are still here. Try again."
        }
    }

    private var terminalNewSessionSetup: VoiceMuxRootModel.ConnectionSetupState? {
        guard isSessionSwitcherPresented,
              let setup = model.connectionSetup,
              case .newWorkspace = setup.mode else {
            return nil
        }
        return setup
    }

    private func presentationDetents(
        for mode: VoiceMuxRootModel.SetupMode
    ) -> Set<PresentationDetent> {
        switch mode {
        case .newServer, .editServer:
            [.large]
        case .newWorkspace, .editWorkspace:
            [.medium, .large]
        }
    }

    private func connectionSetupView(
        _ setup: VoiceMuxRootModel.ConnectionSetupState,
        showsServerSummaryForNewSession: Bool,
        isClosing: Bool,
        onSave: @escaping @MainActor () -> Void
    ) -> some View {
        let setupSessionID = model.setupSessionID
        let serverID = setup.mode.existingServerID
        // An edited path, address or account wasn't checked, so the server's last check doesn't describe it.
        let checkedBackends = serverID.flatMap { model.library.server(id: $0) }.map { server in
            Set([SessionBackend.tmux].filter { setup.draft.checksSameExecutable(as: server, for: $0) })
        } ?? []
        let discovery = model.sessionDiscovery(for: serverID)
        return ConnectionSetupView(
            draft: setup.draft,
            validation: setup.validation,
            mode: setup.mode,
            setupSessionID: setupSessionID,
            isActionInProgress: model.isSetupActionInProgress,
            showsServerSummaryForNewSession: showsServerSummaryForNewSession,
            backendProblems: serverID.map { serverID in
                model.discoveryNotices(for: serverID).backendProblems.filter { checkedBackends.contains($0.key) }
            } ?? [:],
            foundExecutables: Dictionary(uniqueKeysWithValues: checkedBackends.compactMap { backend in
                discovery[backend].executablePath.map { (backend, $0) }
            }),
            opensAdvanced: setup.mode.existingServerID.map { serverID in
                model.discoveryNotices(for: serverID).showsBackendProblem(
                    savedBackends: Set(model.library.workspaces(for: serverID).map(\.backend))
                )
            } ?? false,
            isClosing: isClosing,
            onChange: model.updateDraft,
            onConnect: onSave,
            publicKeyInstallTarget: { draft in
                try model.publicKeyInstallTarget(for: draft)
            },
            preflightPublicKeyInstallation: { draft in
                try await model.preflightPublicKeyInstallation(
                    draft,
                    setupSessionID: setupSessionID
                )
            },
            appendPublicKey: { draft, password in
                try await model.appendPublicKey(
                    draft,
                    password: password,
                    setupSessionID: setupSessionID
                )
            },
            verifyPublicKeyInstallation: { draft in
                try await model.verifyPublicKeyInstallation(
                    draft,
                    setupSessionID: setupSessionID
                )
            },
            trustSetupHostKey: { challenge in
                try model.trustSetupHostKey(
                    challenge,
                    setupSessionID: setupSessionID
                )
            }
        )
    }

    private func saveConnectionSetupSheet() {
        Task {
            if let serverID = await model.saveAndConnect() {
                presentedServerID = serverID
            }
        }
    }

    private func saveSessionFromTerminal() {
        Task {
            _ = await model.saveAndConnect()
            if model.connectionSetup == nil {
                isSessionSwitcherPresented = false
            }
        }
    }

    private func cancelSessionSetupIfNeeded() {
        guard let mode = model.connectionSetup?.mode,
              case .newWorkspace = mode else { return }
        model.cancelSetup()
    }

    private var selectedTerminalID: SavedWorkspace.ID? {
        guard case .terminal(let id) = model.state else {
            return nil
        }

        return id
    }

    private var isAgentSetUp: Bool {
        !(model.agentConfiguration?.agentID.isEmpty ?? true)
    }

    /// The drawer's set-up hint: docks the agent, then opens Settings at the agent's section once the drawer's
    /// sheet has gone, since one sheet can't come up while another is still leaving.
    private func openAgentSettings() {
        VoiceMuxLog.info(.agent, "setup.open")
        model.agent.presentation = .docked
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            terminalSettingsOpensAtAgent = true
            isTerminalSettingsPresented = true
        }
    }

    /// The terminal on screen sets the window's theme. Terminals stay alive
    /// behind Home, which wears the library's theme: this device's, else the built-in one.
    private var setupContext: SetupContext {
        SetupContext(model: model, shortcutStore: shortcutStore, environment: VoiceMuxProcessEnvironment.current)
    }

    /// Once per launch, with the library loaded: the first-run wizard for someone new, or where a cut-short first
    /// run left off. Someone with servers, or who used the app before setup existed, isn't shown it.
    private func presentFirstRunIfNeeded() {
        guard !hasCheckedFirstRun else { return }
        hasCheckedFirstRun = true
        let environment = VoiceMuxProcessEnvironment.current
        let progress = SetupProgressStore.current
        let hasPriorUse = SetupPriorUse.detect(
            storageRoot: (try? ApplicationStorage.voicemuxRoot()) ?? FileManager.default.temporaryDirectory,
            composerHistoryFile: ComposerHistoryStore.defaultDirectory.appendingPathComponent("history.json"),
            defaults: .standard
        )
        SetupPriorUse.markLaunched(defaults: .standard)
        let start = SetupLaunchPolicy.start(
            environment: environment, isFirstRunFinished: progress.isFirstRunFinished,
            hasServers: !model.library.servers.isEmpty, hasPriorUse: hasPriorUse, outcomes: progress.outcomes
        )
        switch start {
        case .welcome:
            setupRun = SetupRun(kind: .firstLaunch, steps: SetupStepCatalog.fullSteps(context: setupContext), progress: progress)
        case .step(let id):
            setupRun = SetupRun(
                kind: .firstLaunch, steps: SetupStepCatalog.fullSteps(context: setupContext), progress: progress,
                startingAt: id
            )
        case .focused(let focus):
            setupRun = SetupStepCatalog.focusedRun(focus, context: setupContext)
        case nil:
            if !progress.isFirstRunFinished { progress.isFirstRunFinished = true }
        }
    }

    private var shownTerminalTheme: TerminalTheme {
        guard let selectedTerminalID,
              let entry = model.activeTerminalScreenEntries.first(where: { $0.id == selectedTerminalID })
        else { return model.onScreenTerminalSettings.theme }
        return entry.presentation.terminalTheme
    }

    private var visibleTerminalID: SavedWorkspace.ID? {
        selectedTerminalID ?? retainedTerminalID ?? model.activeTerminalScreenEntries.first?.id
    }

    private var selectedActiveSession: ActiveTerminalSession? {
        guard let selectedTerminalID else { return nil }
        return model.activeSessions.first { $0.id == selectedTerminalID }
    }

    #if DEBUG
    private var agentDeveloperActions: AgentDeveloperActions {
        AgentDeveloperActions(
            isEnabled: { model.usesSDKWidget },
            setEnabled: { await model.setUsesSDKWidget($0) }
        )
    }
    #else
    private var agentDeveloperActions: Void { () }
    #endif

    private var agentSettingsActions: AgentSettingsActions {
        AgentSettingsActions(
            configuration: { model.agentConfiguration },
            hasStoredSecret: { await model.hasStoredAgentSecret() },
            save: { configuration, secret in
                try await model.saveAgentConfiguration(configuration, secret: secret)
            },
            removeSecret: { try await model.removeAgentSecret() }
        )
    }

    /// The servers and sessions the terminal's navigation menu lists.
    private var navigationContext: TerminalNavigationContext {
        let currentServerID = selectedActiveSession?.target.server.id
        return TerminalNavigationContext(
            servers: TerminalNavigationProjection.servers(model.library.servers, currentServerID: currentServerID),
            currentServerID: currentServerID,
            sessions: { serverID in
                TerminalNavigationProjection.sessions(
                    on: serverID,
                    snapshot: model.library,
                    activeSessions: model.activeSessions,
                    discoveries: model.sessionDiscoveries,
                    selectedSessionID: selectedTerminalID
                )
            },
            refreshSessions: { model.refreshSessions(for: $0) },
            openSession: openNavigationSession,
            sessionRenamed: { route, name in
                // Only the session on screen can be renamed, and it is always an open one.
                guard case .active(let id) = route else { return }
                Task { await model.recordRenamedSession(id, to: name) }
            },
            connectServer: connectNavigationServer,
            // These leave the terminal, or present a sheet of their own, so the agent's sheet docks first; choosing
            // a session, window or pane keeps it up over the terminal they switch.
            newSession: { serverID in
                agentDrawerDocking.presentAfterDocking { _ = model.beginNewWorkspace(for: serverID) }
            },
            addServer: { agentDrawerDocking.presentAfterDocking { model.beginNewServer() } },
            openSettings: { agentDrawerDocking.presentAfterDocking { isTerminalSettingsPresented = true } },
            goHome: { agentDrawerDocking.presentAfterDocking { Task { await model.showLibrary() } } }
        )
    }

    private func openNavigationSession(_ route: TerminalNavigationSession.Route) {
        switch route {
        case .active(let id):
            model.showActiveSession(id)
        case .recent(let id):
            traceSessionOpenTap(id)
            Task { await model.connect(to: id) }
        case .available(let identity):
            Task { await model.connectToDiscoveredSession(identity.locator, on: identity.serverID) }
        }
    }

    /// A server's own session to land in: one open on it, else the one opened last, else a new one.
    private func connectNavigationServer(_ serverID: SavedServer.ID) {
        if let active = VoiceMuxActiveSessionCollection.sortedForDisplay(model.activeSessions)
            .first(where: { $0.target.server.id == serverID }) {
            model.showActiveSession(active.id)
        } else if let recent = model.library.workspaces
            .filter({ $0.serverID == serverID })
            .max(by: { $0.lastOpenedAt < $1.lastOpenedAt }) {
            openNavigationSession(.recent(recent.id))
        } else {
            _ = model.beginNewWorkspace(for: serverID)
        }
    }

    /// Opens the session switcher, once the agent drawer (when up) has docked and gone.
    private func showSessions() {
        agentDrawerDocking.presentAfterDocking { isSessionSwitcherPresented = true }
    }

    private var usesSDKWidget: Bool {
        #if DEBUG
        model.usesSDKWidget
        #else
        false
        #endif
    }

    private var activeTerminalLayer: some View {
        ZStack {
            ForEach(model.activeTerminalScreenEntries) { entry in
                let isSelected = selectedTerminalID == entry.id
                let isVisible = visibleTerminalID == entry.id
                ActiveTerminalSessionView(
                    entry: entry,
                    isSelected: isSelected,
                    // Settings counts too: under it, the composer must not take the keyboard back when another
                    // sheet (the share sheet) takes first responder.
                    isAppSheetPresented: (isSessionSwitcherPresented || model.connectionSetup != nil
                        || isTerminalSettingsPresented) && isSelected,
                    composer: composer,
                    shortcutStore: shortcutStore,
                    onReconnect: {
                        model.reconnectActiveSession(entry.id, source: .manualButton)
                    },
                    onCloseSession: {
                        model.disconnectActiveSession(entry.id)
                    },
                    onRestartSession: {
                        model.reconnectActiveSession(entry.id, source: .restart)
                    },
                    onUpdateCredentials: {
                        Task {
                            await model.beginCredentialRepair(for: entry.id)
                        }
                    },
                    onEditServer: {
                        Task {
                            await model.beginServerRepair(for: entry.id)
                        }
                    },
                    onTrustHostKey: {
                        model.trustHostKeyAndReconnect(entry.id)
                    },
                    onReconnectedScreenDrawn: {
                        model.handleReconnectedScreenDrawn(entry.id)
                    },
                    onTextPinch: { pinch in
                        model.handleTerminalTextPinch(entry.id, pinch)
                    },
                    onShowSessions: showSessions,
                    onShowLibrary: {
                        // The terminal gives up the keyboard once Home replaces it, as the screen decides;
                        // a resign here as well would be taken back while the terminal is still on screen.
                        Task { await model.showLibrary() }
                    },
                    navigationContext: { navigationContext }
                )
                .id(entry.instanceID)
                .opacity(isVisible ? 1 : 0)
                .allowsHitTesting(isSelected)
                .accessibilityHidden(!isSelected)
                .zIndex(isVisible ? 1 : 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #if DEBUG || VOICEMUX_LIVE_UI_TESTING
        .overlay(alignment: .topLeading) {
            // The Sessions button sits under the drawer's medium detent; UI tests reach the same path here.
            if selectedTerminalID != nil, AgentDebugProbeModel.isActive {
                Button(action: showSessions) {
                    Color.clear
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show sessions")
                .accessibilityIdentifier("agent.debug.show-sessions")
                .padding(.top, 160)
            }
        }
        .overlay(alignment: .topLeading) {
            // Asks for the server's sign-in to be fixed, as a tool opening a session can, from above the drawer.
            if let selectedTerminalID, AgentDebugProbeModel.isActive {
                Button {
                    Task { await model.beginServerRepair(for: selectedTerminalID) }
                } label: {
                    Color.clear
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Fix server sign-in")
                .accessibilityIdentifier("agent.debug.repair-server")
                .padding(.top, 220)
            }
        }
        #endif
        #if DEBUG
        .overlay {
            if selectedTerminalID != nil, model.usesSDKWidget {
                AgentWidgetReferenceOverlay(
                    configuration: model.agentConfiguration,
                    tools: model.agentWidgetToolBridge,
                    appSecret: { await model.agentAppSecretForWidget() }
                )
                // The terminal's bottom toolbar sits at the foot of the screen; keep the widget's launcher above it.
                .padding(.bottom, GhosttyKeyboardChromeSizing.baselineHeight + 8)
            }
        }
        #endif
        // The terminal screen shows the agent's dock above its toolbar keys; the SDK widget replaces it.
        .environment(\.agentDockSession, usesSDKWidget ? nil : model.agent)
        .environment(\.agentDockApprovals, usesSDKWidget ? nil : model.approvalCoordinator)
        // Expanding the dock opens the drawer over the terminal, which stays usable above its medium detent; voice
        // is the same sheet at full height, and can show anywhere, Home included.
        .agentSheet(
            session: model.agent,
            theme: shownTerminalTheme,
            // Over a terminal, or on Home, where it collapses to the Ask bar.
            isDrawerAvailable: (selectedTerminalID != nil || isHomeShown) && !usesSDKWidget
                && !isSessionSwitcherPresented && model.connectionSetup == nil,
            isVoiceAvailable: !usesSDKWidget && !isSessionSwitcherPresented && model.connectionSetup == nil,
            docking: agentDrawerDocking,
            voice: AgentSheetVoice(
                audio: model.agentAudio,
                context: model.agentContext,
                approvals: model.approvalCoordinator,
                terminal: agentVoiceTerminal,
                activity: model.router.activity
            ),
            approvalCard: { [cards = model.approvalCards] record in
                AnyView(AgentApprovalCardSlot(record: record, store: cards))
            }
        )
        // The pane or window the request under review, or a running tool, acts on is outlined in the terminal
        // behind the drawer; an action out of sight is named in the dock, or in the drawer while it is up, so
        // outside the drawer's sheet.
        // With no agent set up, the drawer offers to set one up.
        .environment(\.agentSetUp, isAgentSetUp ? nil : AgentSetUpAction { openAgentSettings() })
        .modifier(AgentHighlightSource(model: model.agentHighlights) { activity in
            Task { await model.showAgentActivity(activity) }
        })
        .environment(\.logExportSessions, { [model] in model.logExportSessionLines() })
        // Offers starting voice to the dock, the drawer and the Ask bar.
        .agentVoiceMode(audio: model.agentAudio, docking: agentDrawerDocking)
        // Outside the agent's sheet, so the drawer and the voice screen see the calls too.
        .modifier(AgentActionsSource(tracker: model.router.activity))
        // The selected terminal screen's location, for the top of the agent's sheet, which is presented out here.
        .environment(locationBridge)
    }

    /// Where the voice screen's "!" control and escape go: the drawer, over the terminal on screen
    /// or on Home, which hosts it too. Only with neither shown (the app still loading) does the terminal kept
    /// behind open first.
    private var agentVoiceTerminal: AgentVoiceTerminal {
        if selectedTerminalID != nil || isHomeShown { return .shown }
        guard let id = visibleTerminalID else { return AgentVoiceTerminal(isShown: false, open: nil) }
        return AgentVoiceTerminal(isShown: false, open: { model.showActiveSession(id) })
    }

    /// A server's session names in the order `open_session` looks for one: its open sessions, then the tmux
    /// sessions discovery found.
    private func agentSessionNameTiers(_ serverID: SavedServer.ID) -> [[String]] {
        let discovery = model.sessionDiscovery(for: serverID)
        return [
            model.activeSessions.filter { $0.target.server.id == serverID }.map(\.target.workspace.sessionName),
            discovery.tmux.sessions.map(\.name),
        ]
    }

    /// Whether Home is on screen, as `routeLayer` shows it.
    private var isHomeShown: Bool {
        switch model.state {
        case .library: true
        case .terminal(let id): !model.activeSessions.contains { $0.id == id }
        case .loading, .failed: false
        }
    }

    @ViewBuilder
    private var routeLayer: some View {
        routeContent.logsScreen(screenName)
    }

    /// The screen on show, for the log: Home, a server's page over it, a terminal, or neither yet.
    private var screenName: String {
        switch model.state {
        case .loading: "loading"
        case .failed: "failed"
        case .library, .terminal:
            if !isHomeShown { "terminal" } else if presentedServerID != nil { "server" } else { "home" }
        }
    }

    @ViewBuilder
    private var routeContent: some View {
        switch model.state {
        case .library:
            libraryStack

        case .terminal(let id):
            if !model.activeSessions.contains(where: { $0.id == id }) {
                libraryStack
            }

        case .loading, .failed:
            EmptyView()
        }
    }

    private var libraryStack: some View {
        NavigationStack {
            ConnectionLibraryView(
                snapshot: model.library,
                activeSessions: model.activeSessions,
                discoveries: model.sessionDiscoveries,
                terminalSettings: model.libraryTerminalSettings,
                settingsModel: model,
                shortcutStore: shortcutStore,
                presentedServerID: $presentedServerID,
                onAddServer: model.beginNewServer,
                onAddWorkspace: { serverID, showsServerSummary in
                    connectionSetupSheetShowsServerSummary = showsServerSummary
                    _ = model.beginNewWorkspace(for: serverID)
                },
                onEditServer: { serverID in
                    Task { await model.beginEditServer(serverID: serverID) }
                },
                onEditWorkspace: { serverID, workspaceID in
                    Task { await model.beginEditWorkspace(serverID: serverID, workspaceID: workspaceID) }
                },
                onConnect: { workspaceID in
                    traceSessionOpenTap(workspaceID)
                    Task { await model.connect(to: workspaceID) }
                },
                onConnectAvailableSession: { serverID, locator in
                    Task {
                        await model.connectToDiscoveredSession(locator, on: serverID)
                    }
                },
                onRefreshServerSessions: { serverID in
                    await model.refreshSessionsAndWait(for: serverID)
                },
                onTrustDiscoveryHostKey: model.trustSessionDiscoveryHostKey,
                onShowActiveSession: { workspaceID in
                    GhosttyRuntimeTrace.flowBegin(
                        sessionShowFlowID(workspaceID),
                        event: "ui.tap.activeSession",
                        fields: ["workspaceID": workspaceID.uuidString]
                    )
                    model.showActiveSession(workspaceID)
                },
                onDisconnectActiveSession: model.disconnectActiveSession,
                onDeleteServer: { serverID in
                    Task { await model.deleteServer(serverID) }
                },
                onDeleteWorkspace: { workspaceID in
                    Task { await model.deleteWorkspace(workspaceID) }
                }
            )
            // Home's way to the agent, over the list's foot; the drawer collapses to it here.
            .safeAreaInset(edge: .bottom) {
                if !usesSDKWidget {
                    AgentAskBar(
                        session: model.agent,
                        startVoice: AgentStartVoiceAction(audio: model.agentAudio, docking: agentDrawerDocking)
                    )
                }
            }
        }
        // The row the agent is opening shows it.
        .agentHomeHighlight(from: model.agent, servers: model.library.servers, sessionTiers: agentSessionNameTiers)
        .modifier(VoiceMuxLegacyBarTint())
        .zIndex(2)
    }

    private func traceSessionOpenTap(_ workspaceID: SavedWorkspace.ID) {
        var fields = ["workspaceID": workspaceID.uuidString]
        if let workspace = model.library.workspace(id: workspaceID) {
            fields["session"] = workspace.sessionName
            if let server = model.library.server(id: workspace.serverID) {
                fields["server"] = server.displayName
                fields["host"] = server.host
            }
        }

        GhosttyRuntimeTrace.flowBegin(
            sessionOpenFlowID(workspaceID),
            event: "ui.tap.session",
            fields: fields
        )
    }

    private func sessionOpenFlowID(_ workspaceID: SavedWorkspace.ID) -> String {
        "session.open.\(workspaceID.uuidString)"
    }

    private func sessionShowFlowID(_ workspaceID: SavedWorkspace.ID) -> String {
        "session.show.\(workspaceID.uuidString)"
    }

}

private extension View {
    func tailscaleSSHCheckAlert(
        request: Binding<TailscaleSSHCheckRequest?>,
        isActive: Bool
    ) -> some View {
        modifier(
            TailscaleSSHCheckAlertModifier(
                request: request,
                isActive: isActive
            )
        )
    }
}

private struct TailscaleSSHCheckAlertModifier: ViewModifier {
    @Binding var request: TailscaleSSHCheckRequest?
    @State private var browserRequest: TailscaleSSHCheckRequest?
    let isActive: Bool

    func body(content: Content) -> some View {
        content.alert(
            "Verify Tailscale SSH",
            isPresented: isPresented,
            presenting: request
        ) { request in
            Button("Open Browser") {
                browserRequest = request
            }
            Button("Cancel Connection", role: .cancel) {
                request.cancel()
            }
        } message: { _ in
            Text(
                "Tailscale requires verification for this SSH connection. " +
                "Complete it in your browser, then return to VoiceMux."
            )
        }
        .logsPresentation("tailscale-browser", isPresented: browserRequest != nil)
        .sheet(item: $browserRequest) { request in
            TailscaleSSHVerificationBrowser(
                verificationURL: request.challenge.verificationURL
            )
            .ignoresSafeArea()
            .accessibilityIdentifier("tailscale-check.browser")
        }
        .onChange(of: request) { _, currentRequest in
            guard let browserRequest, browserRequest != currentRequest else { return }
            self.browserRequest = nil
        }
    }

    private var isPresented: Binding<Bool> {
        Binding(
            get: { isActive && request != nil && browserRequest == nil },
            set: { _ in }
        )
    }
}

private struct TailscaleSSHVerificationBrowser: UIViewControllerRepresentable {
    let verificationURL: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: verificationURL)
        controller.dismissButtonStyle = .done
        return controller
    }

    func updateUIViewController(
        _ uiViewController: SFSafariViewController,
        context: Context
    ) {
    }
}

struct VoiceMuxAppLifecycleProjection: Equatable {
    let scenePhase: ScenePhase
    let appLifecyclePhase: GhosttyAppLifecyclePhase

    init(scenePhase: ScenePhase) {
        self.scenePhase = scenePhase
        switch scenePhase {
        case .active:
            self.appLifecyclePhase = .active
        case .inactive:
            self.appLifecyclePhase = .inactive
        case .background:
            self.appLifecyclePhase = .background
        @unknown default:
            self.appLifecyclePhase = .inactive
        }
    }
}

private struct ActiveTerminalSessionView: View {
    let entry: ActiveTerminalScreenEntry
    let isSelected: Bool
    let isAppSheetPresented: Bool
    let composer: GhosttyComposerModel
    let shortcutStore: ShortcutStore
    let onReconnect: () -> Void
    let onCloseSession: () -> Void
    let onRestartSession: () -> Void
    let onUpdateCredentials: () -> Void
    let onEditServer: () -> Void
    let onTrustHostKey: () -> Void
    let onReconnectedScreenDrawn: () -> Void
    let onTextPinch: (GhosttyTextPinch) -> Void
    let onShowSessions: () -> Void
    let onShowLibrary: () -> Void
    let navigationContext: () -> TerminalNavigationContext

    @StateObject private var previewSession: TerminalPreviewSession

    init(
        entry: ActiveTerminalScreenEntry,
        isSelected: Bool,
        isAppSheetPresented: Bool,
        composer: GhosttyComposerModel,
        shortcutStore: ShortcutStore,
        onReconnect: @escaping () -> Void,
        onCloseSession: @escaping () -> Void,
        onRestartSession: @escaping () -> Void,
        onUpdateCredentials: @escaping () -> Void,
        onEditServer: @escaping () -> Void,
        onTrustHostKey: @escaping () -> Void,
        onReconnectedScreenDrawn: @escaping () -> Void,
        onTextPinch: @escaping (GhosttyTextPinch) -> Void,
        onShowSessions: @escaping () -> Void,
        onShowLibrary: @escaping () -> Void,
        navigationContext: @escaping () -> TerminalNavigationContext
    ) {
        self.entry = entry
        self.isSelected = isSelected
        self.isAppSheetPresented = isAppSheetPresented
        self.composer = composer
        self.shortcutStore = shortcutStore
        self.onReconnect = onReconnect
        self.onCloseSession = onCloseSession
        self.onRestartSession = onRestartSession
        self.onUpdateCredentials = onUpdateCredentials
        self.onEditServer = onEditServer
        self.onTrustHostKey = onTrustHostKey
        self.onReconnectedScreenDrawn = onReconnectedScreenDrawn
        self.onTextPinch = onTextPinch
        self.onShowSessions = onShowSessions
        self.onShowLibrary = onShowLibrary
        self.navigationContext = navigationContext
        _previewSession = StateObject(
            wrappedValue: TerminalPreviewSession(
                client: entry.terminalPreviewClientFactory(),
                serverDisplayName: entry.runtime.target.server.displayName
            )
        )
    }

    var body: some View {
        Group {
            switch entry.runtime {
            case .tmux(let model):
                screen(model.terminalScreenAdapter)
            }
        }
        .sheet(isPresented: previewSheetBinding) {
            TerminalPreviewView(
                session: previewSession,
                terminalTheme: entry.presentation.terminalTheme,
                terminalSettings: entry.terminalSettings
            )
        }
    }

    /// The preview sheet is up while the session has something to show; a swipe down closes the preview.
    private var previewSheetBinding: Binding<Bool> {
        Binding(
            get: { previewSession.isPresented },
            set: { isPresented in
                if !isPresented, previewSession.isPresented { previewSession.close() }
            }
        )
    }

    private func screen<Model: GhosttyTerminalScreenModeling>(_ model: Model) -> some View {
        GhosttySurfaceScreen(
            model: model,
            presentation: entry.presentation,
            isSelected: isSelected,
            composer: composer,
            reconnectCarryover: entry.reconnectCarryover,
            isTerminalCovered: isAppSheetPresented || previewSession.isPresented,
            shortcutStore: shortcutStore,
            attachmentTransferServiceFactory: entry.attachmentTransferServiceFactory,
            shellHistory: entry.shellHistory,
            onPreviewSelection: previewSelectionHandler,
            onReconnect: onReconnect,
            onCloseSession: onCloseSession,
            onRestartSession: onRestartSession,
            onShowSessions: onShowSessions,
            onShowLibrary: onShowLibrary,
            navigationContext: navigationContext,
            onUpdateCredentials: onUpdateCredentials,
            onEditServer: onEditServer,
            onTrustHostKey: onTrustHostKey,
            onReconnectedScreenDrawn: onReconnectedScreenDrawn,
            onTextPinch: onTextPinch
        )
    }

    /// A preview resolves a relative path in the directory of the pane it was printed in.
    private var previewSelectionHandler: ((UUID, TerminalPreviewCandidate) -> Void)? {
        guard previewSession.canOpenPreview else { return nil }
        let runtime = entry.runtime
        return { [previewSession] surfaceID, candidate in
            previewSession.open(
                candidate,
                resolvingPathWith: runtime.terminalPreviewPathResolver(
                    for: candidate,
                    from: surfaceID
                )
            )
        }
    }
}

/// What deleting a server removes, worded for the confirmation that comes before it. Mirrors
/// `VoiceMuxRootModel.deleteServer`: the server's saved sessions always go; its sign-in goes only when no
/// other server shares it. VoiceMux only ever detaches from sessions, so they keep running on the server.
struct ServerDeletionConfirmation: Equatable {
    let title: String
    let message: String

    init(server: SavedServer, snapshot: ConnectionLibrarySnapshot) {
        title = "Delete \u{201C}\(server.displayName)\u{201D}?"

        var sentences: [String] = []
        let sessionCount = snapshot.workspaces.filter { $0.serverID == server.id }.count
        switch sessionCount {
        case 0:
            break
        case 1:
            sentences.append("Its saved session is removed from VoiceMux.")
        default:
            sentences.append("Its \(sessionCount) saved sessions are removed from VoiceMux.")
        }

        let sharesSignIn = snapshot.servers.contains {
            $0.id != server.id && $0.identityID == server.identityID
        }
        if !sharesSignIn {
            switch snapshot.identity(id: server.identityID)?.authenticationKind {
            case .privateKey:
                sentences.append(
                    "Its private key is deleted from this device. If VoiceMux generated it, there is no other copy."
                )
            case .password:
                sentences.append("Its saved password is deleted.")
            case .some(.none), nil:
                break
            }
        }

        sentences.append("Sessions on the server keep running.")
        message = sentences.joined(separator: " ")
    }
}

private struct ConnectionLibraryView: View {
    private static let collapsedConnectedSessionCount = 3
    private static let collapsedRecentSessionCount = 5

    let snapshot: ConnectionLibrarySnapshot
    let activeSessions: [ActiveTerminalSession]
    let discoveries: [SavedServer.ID: ServerSessionDiscovery]
    /// The settings the library shows (`libraryTerminalSettings`), which the terminal renderer warms up with.
    let terminalSettings: TerminalSettings
    /// What Settings shows and edits: in the library, this iPhone's settings and the defaults.
    let settingsModel: VoiceMuxRootModel
    let shortcutStore: ShortcutStore
    @Binding var presentedServerID: SavedServer.ID?
    let onAddServer: () -> Void
    let onAddWorkspace: (SavedServer.ID, Bool) -> Void
    let onEditServer: (SavedServer.ID) -> Void
    let onEditWorkspace: (SavedServer.ID, SavedWorkspace.ID) -> Void
    let onConnect: (SavedWorkspace.ID) -> Void
    let onConnectAvailableSession: (SavedServer.ID, SessionLocator) -> Void
    let onRefreshServerSessions: (SavedServer.ID) async -> Void
    let onTrustDiscoveryHostKey: (SSHHostKeyTrustChallenge) -> Void
    let onShowActiveSession: (SavedWorkspace.ID) -> Void
    let onDisconnectActiveSession: (SavedWorkspace.ID) -> Void
    let onDeleteServer: (SavedServer.ID) -> Void
    let onDeleteWorkspace: (SavedWorkspace.ID) -> Void

    @State private var showsAllConnectedSessions = false
    @State private var showsAllRecentSessions = false
    @State private var serverPendingDeletion: SavedServer?

    var body: some View {
        let sessionProjection = SessionSwitcherProjection(
            snapshot: snapshot,
            activeSessions: activeSessions,
            discoveries: discoveries,
            selectedSessionID: nil
        )

        Group {
            if snapshot.servers.isEmpty {
                LibraryEmptyState(onAddServer: onAddServer)
            } else {
                List {
                    // A line under each item, none above a section.
                    Group {
                        activeSessionsSection
                        recentSessionsSection
                        serversSection(sessionProjection: sessionProjection)
                    }
                    .listSectionSeparator(.hidden, edges: .top)
                }
                // Inset grouped sections, on a shade of the terminal background (`homeListRowSurface`).
                .listStyle(.insetGrouped)
                .accessibilityIdentifier("library.list")
            }
        }
        .alert(
            serverPendingDeletion.map { ServerDeletionConfirmation(server: $0, snapshot: snapshot).title } ?? "",
            isPresented: Binding(
                get: { serverPendingDeletion != nil },
                set: { if !$0 { serverPendingDeletion = nil } }
            ),
            presenting: serverPendingDeletion
        ) { server in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                onDeleteServer(server.id)
            }
        } message: { server in
            Text(ServerDeletionConfirmation(server: server, snapshot: snapshot).message)
        }
        .libraryHomeGroupedScrollBackground()
        .task(id: terminalRendererWarmupID) {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            GhosttyKitRuntime.prewarmTerminalRenderer(terminalSettings: terminalSettings.drawnInTerminal)
        }
        .navigationTitle("Home")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink {
                    TerminalSettingsView(
                        model: settingsModel,
                        shortcutStore: shortcutStore
                    )
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("Settings")
                .accessibilityIdentifier("library.settings")
            }

            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(action: onAddServer) {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Add Server")
                .accessibilityIdentifier("library.add-server")
            }
        }
        .navigationDestination(isPresented: presentedServerIsActive) {
            if let presentedServerID,
               let server = snapshot.server(id: presentedServerID) {
                serverDetail(
                    for: server,
                    availableSessions: sessionProjection.availableSessions(on: server.id)
                )
            }
        }
    }

    private var presentedServerIsActive: Binding<Bool> {
        Binding(
            get: { presentedServerID != nil },
            set: { isActive in
                if !isActive {
                    presentedServerID = nil
                }
            }
        )
    }

    private var terminalRendererWarmupID: String {
        [
            terminalSettings.theme.rawValue,
            terminalSettings.fontSize.map(String.init(describing:)) ?? "default",
        ].joined(separator: ":")
    }

    @ViewBuilder
    private var activeSessionsSection: some View {
        if !sortedActiveSessions.isEmpty {
            Section {
                ForEach(visibleConnectedSessions) { session in
                    Button {
                        onShowActiveSession(session.id)
                    } label: {
                        ActiveSessionLibraryRow(session: session)
                            .accessibilityIdentifier("library.active-session.show")
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing) {
                        HomeSwipeButton("Disconnect", systemImage: "xmark") {
                            disconnectActiveSession(session.id)
                        }
                    }
                    .homeListRowSurface(opening: session.target.server.id, session: session.target.workspace.sessionName)
                }

                if sortedActiveSessions.count > Self.collapsedConnectedSessionCount {
                    Button {
                        withAnimation(.snappy) {
                            showsAllConnectedSessions.toggle()
                        }
                    } label: {
                        DisclosureRowLabel(
                            title: showsAllConnectedSessions ? "Show fewer" : "View all \(sortedActiveSessions.count)",
                            systemImage: showsAllConnectedSessions ? "chevron.up" : "chevron.down"
                        )
                    }
                    .accessibilityIdentifier("library.connected-sessions.toggle")
                    .homeListRowSurface()
                }
            } header: {
                VoiceMuxSectionHeader("Active Sessions")
            }
        }
    }

    @ViewBuilder
    private var recentSessionsSection: some View {
        if !recentWorkspaces.isEmpty {
            Section {
                ForEach(visibleRecentWorkspaces) { workspace in
                    if let server = snapshot.server(id: workspace.serverID) {
                        Button {
                            onConnect(workspace.id)
                        } label: {
                            SessionLibraryRow(
                                server: server,
                                workspace: workspace,
                                runtimeState: nil,
                                subtitleMode: .serverAndLastOpened
                            )
                            .accessibilityIdentifier("library.session.resume")
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing) {
                            HomeSwipeButton("Edit", systemImage: "pencil") {
                                onEditWorkspace(server.id, workspace.id)
                            }

                            HomeSwipeButton("Delete", systemImage: "trash", role: .destructive) {
                                onDeleteWorkspace(workspace.id)
                            }
                        }
                        .homeListRowSurface(opening: server.id, session: workspace.sessionName)
                    }
                }

                if recentWorkspaces.count > Self.collapsedRecentSessionCount {
                    Button {
                        withAnimation(.snappy) {
                            showsAllRecentSessions.toggle()
                        }
                    } label: {
                        DisclosureRowLabel(
                            title: showsAllRecentSessions ? "Show fewer" : "View all \(recentWorkspaces.count)",
                            systemImage: showsAllRecentSessions ? "chevron.up" : "chevron.down"
                        )
                    }
                    .accessibilityIdentifier("library.recent-sessions.toggle")
                    .homeListRowSurface()
                }
            } header: {
                VoiceMuxSectionHeader("Recent Sessions")
            }
        }
    }

    private func serversSection(
        sessionProjection: SessionSwitcherProjection
    ) -> some View {
        Section {
            ForEach(snapshot.servers) { server in
                let workspaces = visibleWorkspaces(for: server.id)
                let latest = workspaces.first

                NavigationLink {
                    serverDetail(
                        for: server,
                        availableSessions: sessionProjection.availableSessions(on: server.id)
                    )
                } label: {
                    ServerLibraryRow(
                        server: server,
                        sessionCount: SessionReconciliation.awaitsFirstList(on: server.id, discoveries: discoveries)
                            ? nil : workspaces.count,
                        connectedSessionCount: connectedSessionCount(for: server.id),
                        latestWorkspace: latest
                    )
                    .padding(.vertical, 4)
                }
                .accessibilityIdentifier("library.server.row")
                .contextMenu {
                    Button {
                        beginNewWorkspace(
                            for: server.id,
                            showsServerSummary: true
                        )
                    } label: {
                        Label("New Session", systemImage: "plus")
                    }

                    if let latest {
                        Button {
                            onConnect(latest.id)
                        } label: {
                            Label("Resume Latest", systemImage: "play.fill")
                        }
                    }

                    Button {
                        onEditServer(server.id)
                    } label: {
                        Label("Edit Server", systemImage: "pencil")
                    }

                    Button(role: .destructive) {
                        serverPendingDeletion = server
                    } label: {
                        Label("Delete Server", systemImage: "trash")
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    // Asks first (`serverPendingDeletion`'s alert).
                    HomeSwipeButton("Delete", systemImage: "trash", role: .destructive) {
                        serverPendingDeletion = server
                    }

                    if let latest {
                        HomeSwipeButton("Resume", systemImage: "play.fill") {
                            onConnect(latest.id)
                        }
                    }
                }
                .swipeActions(edge: .leading) {
                    HomeSwipeButton("New Session", systemImage: "plus") {
                        beginNewWorkspace(
                            for: server.id,
                            showsServerSummary: true
                        )
                    }
                }
                .homeListRowSurface()
            }
        } header: {
            VoiceMuxSectionHeader("Servers")
        }
    }

    private var sortedActiveSessions: [ActiveTerminalSession] {
        VoiceMuxActiveSessionCollection.sortedForDisplay(activeSessions)
    }

    private var visibleConnectedSessions: [ActiveTerminalSession] {
        guard !showsAllConnectedSessions else { return sortedActiveSessions }
        return Array(sortedActiveSessions.prefix(Self.collapsedConnectedSessionCount))
    }

    private var activeWorkspaceIDs: Set<SavedWorkspace.ID> {
        Set(activeSessions.map(\.id))
    }

    private var recentWorkspaces: [SavedWorkspace] {
        snapshot.recentWorkspaces(excluding: activeWorkspaceIDs).filter {
            SessionReconciliation.includesSavedWorkspace(
                $0,
                discoveries: discoveries
            )
        }
    }

    private var visibleRecentWorkspaces: [SavedWorkspace] {
        guard !showsAllRecentSessions else { return recentWorkspaces }
        return Array(recentWorkspaces.prefix(Self.collapsedRecentSessionCount))
    }

    private func connectedSessionCount(for serverID: SavedServer.ID) -> Int {
        activeSessions.filter {
            $0.target.server.id == serverID
                && TerminalRuntimeStateProjection.isRootVisibleConnected($0.runtimeState)
        }.count
    }

    private func visibleWorkspaces(for serverID: SavedServer.ID) -> [SavedWorkspace] {
        snapshot.workspaces(for: serverID).filter { workspace in
            activeWorkspaceIDs.contains(workspace.id)
                || SessionReconciliation.includesSavedWorkspace(
                    workspace,
                    discoveries: discoveries
                )
        }
    }

    private func serverDetail(
        for server: SavedServer,
        availableSessions: [AvailableSessionSwitcherItem]
    ) -> some View {
        ServerDetailView(
            server: server,
            workspaces: visibleWorkspaces(for: server.id),
            activeSessions: activeSessions.filter { $0.target.server.id == server.id },
            discovery: discoveries[server.id] ?? .idle,
            notices: (discoveries[server.id] ?? .idle).notices,
            availableSessions: availableSessions,
            onAddWorkspace: { serverID in
                beginNewWorkspace(
                    for: serverID,
                    showsServerSummary: false
                )
            },
            onEditServer: onEditServer,
            onEditWorkspace: onEditWorkspace,
            onConnect: onConnect,
            onConnectAvailableSession: onConnectAvailableSession,
            onRefreshSessions: onRefreshServerSessions,
            onTrustHostKey: onTrustDiscoveryHostKey,
            onDeleteWorkspace: onDeleteWorkspace
        )
    }

    private func beginNewWorkspace(
        for serverID: SavedServer.ID,
        showsServerSummary: Bool
    ) {
        onAddWorkspace(serverID, showsServerSummary)
    }

    private func disconnectActiveSession(_ sessionID: SavedWorkspace.ID) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true

        withTransaction(transaction) {
            onDisconnectActiveSession(sessionID)
        }
    }
}

private extension View {
    /// The forms' rows sit on Home's section surface, the server forms and the session form alike.
    func connectionSetupListRowSurface() -> some View {
        homeListRowSurface()
    }

    @ViewBuilder
    func connectionSetupChrome(usesLibraryChrome: Bool) -> some View {
        if usesLibraryChrome {
            voicemuxAppGroupedScrollBackground()
        } else {
            scrollContentBackground(.hidden)
        }
    }
}

private struct ServerDetailView: View {
    private static let collapsedWorkspaceCount = 3
    private static let maximumInlineAvailableSessionCount = 3

    let server: SavedServer
    let workspaces: [SavedWorkspace]
    let activeSessions: [ActiveTerminalSession]
    let discovery: ServerSessionDiscovery
    let notices: ServerDiscoveryNotices
    let availableSessions: [AvailableSessionSwitcherItem]
    let onAddWorkspace: (SavedServer.ID) -> Void
    let onEditServer: (SavedServer.ID) -> Void
    let onEditWorkspace: (SavedServer.ID, SavedWorkspace.ID) -> Void
    let onConnect: (SavedWorkspace.ID) -> Void
    let onConnectAvailableSession: (SavedServer.ID, SessionLocator) -> Void
    let onRefreshSessions: (SavedServer.ID) async -> Void
    let onTrustHostKey: (SSHHostKeyTrustChallenge) -> Void
    let onDeleteWorkspace: (SavedWorkspace.ID) -> Void

    @State private var isReviewingHostKey = false
    @State private var showsAllWorkspaces = false

    /// Why the server couldn't be checked, in a line, with what fixes it: new credentials when they were turned
    /// down, another try otherwise.
    @ViewBuilder
    private func checkFailedRow(_ failure: ServerCheckFailure) -> some View {
        switch failure {
        case .authentication:
            ServerStateRow(
                systemImage: "lock.trianglebadge.exclamationmark",
                message: "The server turned down the saved credentials.",
                messageIdentifier: "library.server.check-failed",
                actionTitle: "Update Credentials",
                actionIdentifier: "library.server.update-credentials"
            ) {
                onEditServer(server.id)
            }
        case .offline:
            ServerStateRow(
                systemImage: "wifi.slash",
                message: "No network, so this server can't be checked.",
                messageIdentifier: "library.server.check-failed",
                actionTitle: "Try Again",
                actionIdentifier: "library.server.retry"
            ) { Task { await onRefreshSessions(server.id) } }
        case .unreachable:
            ServerStateRow(
                systemImage: "network.slash",
                message: "Couldn't reach the server. Check the address, port, network, or VPN.",
                messageIdentifier: "library.server.check-failed",
                actionTitle: "Try Again",
                actionIdentifier: "library.server.retry"
            ) { Task { await onRefreshSessions(server.id) } }
        case .other:
            ServerStateRow(
                systemImage: "exclamationmark.triangle",
                message: "Couldn't check this server, so its other sessions aren't listed.",
                messageIdentifier: "library.server.check-failed",
                actionTitle: "Try Again",
                actionIdentifier: "library.server.retry"
            ) { Task { await onRefreshSessions(server.id) } }
        }
    }

    var body: some View {
        List {
            if let challenge = notices.hostKey {
                Section {
                    hostKeyRow(challenge)
                }
                .homeListRowSurface()
            }

            Section(voiceMuxHeader: "Sessions") {
                if notices.isNeitherBackendInstalled {
                    ServerStateRow(
                        systemImage: "terminal",
                        message: "VoiceMux couldn't find tmux on this server.",
                        messageIdentifier: "library.server.no-backend",
                        actionTitle: "Set Paths",
                        actionIdentifier: "library.server.set-paths"
                    ) {
                        onEditServer(server.id)
                    }
                } else if workspaces.isEmpty && availableSessions.isEmpty && discovery.tmux.phase == .loaded {
                    ServerStateRow(
                        systemImage: "tray",
                        message: "No sessions on this server yet.",
                        messageIdentifier: "library.server.no-sessions",
                        actionTitle: "New Session",
                        actionIdentifier: "library.server.new-session.empty"
                    ) {
                        onAddWorkspace(server.id)
                    }
                }

                ForEach(visibleWorkspaces) { workspace in
                    let problem = notices.backendProblems[workspace.backend]
                    Button {
                        if problem?.isFixedByPath == true {
                            onEditServer(server.id)
                        } else {
                            onConnect(workspace.id)
                        }
                    } label: {
                        SessionLibraryRow(
                            server: server,
                            workspace: workspace,
                            runtimeState: activeSession(for: workspace.id)?.runtimeState,
                            subtitleMode: .lastOpenedOnly,
                            problem: problem
                        )
                        .accessibilityIdentifier("library.session.resume")
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing) {
                        HomeSwipeButton("Edit", systemImage: "pencil") {
                            onEditWorkspace(server.id, workspace.id)
                        }

                        HomeSwipeButton("Delete", systemImage: "trash", role: .destructive) {
                            onDeleteWorkspace(workspace.id)
                        }
                    }
                }

                if workspaces.count > Self.collapsedWorkspaceCount {
                    Button {
                        withAnimation(.snappy) {
                            showsAllWorkspaces.toggle()
                        }
                    } label: {
                        DisclosureRowLabel(
                            title: showsAllWorkspaces ? "Show fewer" : "Show more",
                            systemImage: showsAllWorkspaces ? "chevron.up" : "chevron.down"
                        )
                    }
                    .accessibilityIdentifier("library.server.sessions.toggle")
                }

                ForEach(inlineAvailableSessions) { session in
                    Button {
                        onConnectAvailableSession(server.id, session.id.locator)
                    } label: {
                        AvailableServerSessionRow(session: session)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("library.server.available.session")
                }

                if discovery.isLoading || discovery.isIdle {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Checking the server…")
                            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    }
                    .accessibilityIdentifier("library.server.available.loading")
                } else if let failure = notices.checkFailure {
                    checkFailedRow(failure)
                }

                if availableSessions.count > Self.maximumInlineAvailableSessionCount {
                    NavigationLink {
                        ServerAvailableSessionsView(
                            sessions: availableSessions,
                            onSelect: { locator in
                                onConnectAvailableSession(server.id, locator)
                            }
                        )
                    } label: {
                        Text("Show All")
                    }
                    .accessibilityIdentifier("library.server.available.view-all")
                }
            }
            .homeListRowSurface()
        }
        .listStyle(.insetGrouped)
        .libraryHomeGroupedScrollBackground()
        .refreshable {
            await onRefreshSessions(server.id)
        }
        .task(id: server.id) {
            guard discovery.hasIdleBackend else { return }
            await onRefreshSessions(server.id)
        }
        .navigationTitle(server.displayName, withSubtitle: server.displayAddress)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("library.server.detail")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    onEditServer(server.id)
                } label: {
                    Text("Edit")
                }
                .accessibilityLabel("Edit Server")
                .accessibilityIdentifier("library.server.edit")
            }
            if #available(iOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    onAddWorkspace(server.id)
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("New Session")
                .accessibilityIdentifier("library.server.new-session.toolbar")
            }
        }
        .alert(
            "Trust This Server?",
            isPresented: $isReviewingHostKey,
            presenting: discovery.hostKeyChallenge
        ) { challenge in
            Button("Cancel", role: .cancel) {}
            if challenge.receivedKeyFingerprint != nil {
                Button(challenge.kind == .changed ? "Update Trust" : "Trust Server") {
                    onTrustHostKey(challenge)
                }
            }
        } message: { challenge in
            Text(sshHostKeyTrustMessage(for: challenge))
        }
    }

    private var activeWorkspaceIDs: Set<SavedWorkspace.ID> {
        Set(activeSessions.map(\.id))
    }

    private func activeSession(for workspaceID: SavedWorkspace.ID) -> ActiveTerminalSession? {
        activeSessions.first { $0.id == workspaceID }
    }

    private var visibleWorkspaces: [SavedWorkspace] {
        guard !showsAllWorkspaces else { return workspaces }
        return Array(workspaces.prefix(Self.collapsedWorkspaceCount))
    }

    private var inlineAvailableSessions: [AvailableSessionSwitcherItem] {
        Array(availableSessions.prefix(Self.maximumInlineAvailableSessionCount))
    }

    /// At the top: nothing on the server can be checked until the key is reviewed. A key seen for the first
    /// time is routine; only a changed key, which can mean someone is in the middle, is red.
    private func hostKeyRow(_ challenge: SSHHostKeyTrustChallenge) -> some View {
        let isChanged = challenge.kind == .changed
        return Button {
            isReviewingHostKey = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isChanged ? "exclamationmark.triangle.fill" : "checkmark.shield")
                    .font(VoiceMuxFont.title3)
                    .foregroundStyle(isChanged ? Color.red : Color.secondary)
                    .frame(width: 30)

                VStack(alignment: .leading, spacing: 2) {
                    Text(isChanged ? "Host key changed" : "Verify this server")
                        .font(VoiceMuxFont.headline)
                        .foregroundStyle(isChanged ? Color.red : VoiceMuxAccent.fill)
                    Text(isChanged ? "VoiceMux won't connect until you review it." : "First connection. Check its host key.")
                        .font(VoiceMuxFont.subheadline)
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                }

                Spacer(minLength: 8)

                LibraryRowChevron()
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("library.server.host-key")
    }
}

private func sshHostKeyTrustMessage(for challenge: SSHHostKeyTrustChallenge) -> String {
    guard let fingerprint = challenge.receivedKeyFingerprintLines else {
        return "VoiceMux couldn’t verify the SSH host key for \(challenge.displayHost), so trust is unavailable."
    }
    if challenge.kind == .changed {
        return "The SSH host key for \(challenge.displayHost) changed. Update trust only if this fingerprint is correct:\n\n\(fingerprint)"
    }
    return "Trust only if this fingerprint matches \(challenge.displayHost):\n\n\(fingerprint)"
}

private struct AvailableServerSessionRow: View {
    let session: AvailableSessionSwitcherItem

    private var sessionName: String {
        session.id.locator.name
    }

    private var detail: String {
        return session.isRunning ? "On the server" : "Stopped"
    }

    var body: some View {
        HStack(spacing: 12) {
            LibraryHomeRowIcon(systemName: session.id.locator.backend.homeRowSymbol)

            VStack(alignment: .leading, spacing: 4) {
                Text(sessionName)
                    .font(VoiceMuxFont.headline)
                    .voicemuxRowLineLimit()
                    .truncationMode(.middle)
                Text(detail)
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            LibraryRowChevron()
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(sessionName), \(session.id.locator.backend.displayName), \(detail)")
        .accessibilityHint("Add this session to VoiceMux")
        .accessibilityAddTraits(.isButton)
    }
}

private struct ServerAvailableSessionsView: View {
    let sessions: [AvailableSessionSwitcherItem]
    let onSelect: (SessionLocator) -> Void

    @State private var query = ""

    var body: some View {
        List {
            Section {
                ForEach(filteredSessions) { session in
                    Button {
                        onSelect(session.id.locator)
                    } label: {
                        AvailableServerSessionRow(session: session)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("library.server.available.result")
                }

                if filteredSessions.isEmpty {
                    VoiceMuxUnavailableView.search(text: query)
                        .listRowSeparator(.hidden)
                }
            }
            .homeListRowSurface()
        }
        .listStyle(.insetGrouped)
        .libraryHomeGroupedScrollBackground()
        .navigationTitle("Available Sessions")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Search sessions")
    }

    private var filteredSessions: [AvailableSessionSwitcherItem] {
        guard !query.isEmpty else { return sessions }
        return sessions.filter {
            $0.id.locator.name.localizedCaseInsensitiveContains(query)
        }
    }
}

struct DisclosureRowLabel: View {
    let title: String
    let systemImage: String

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(VoiceMuxFont.font(.subheadline, weight: .medium))
            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What a key made on this device means, behind an info button beside it, as iOS puts details beside a
/// Wi-Fi network: the row itself still makes or shows the key.
private struct DeviceKeyInfoButton: View {
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented = true
        } label: {
            Image(systemName: "info.circle")
                .font(VoiceMuxFont.body)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("About Secure Enclave keys")
        .accessibilityIdentifier("connection.private-key.device-key-info")
        .popover(isPresented: $isPresented) {
            Text("The private key is generated and used inside this \(UIDevice.current.model)’s security hardware, the Secure Enclave. It can’t be exported or transferred to another device.")
                .font(VoiceMuxFont.footnote)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 280, alignment: .leading)
                .padding()
                .presentationCompactAdaptation(.popover)
        }
    }
}

/// A Home swipe action: its glyph alone, on the theme's accent, the same accent as the rows' glyphs, Delete
/// included. VoiceOver reads `title` among the row's actions.
private struct HomeSwipeButton: View {
    let title: String
    let systemImage: String
    var role: ButtonRole?
    let action: () -> Void
    @Environment(\.voicemuxAppTheme) private var theme

    init(_ title: String, systemImage: String, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.role = role
        self.action = action
    }

    var body: some View {
        Button(role: role, action: action) {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
        }
        .tint(theme.map(VoiceMuxAccent.color(for:)) ?? VoiceMuxAccent.fill)
        .accessibilityLabel(title)
    }
}

/// Home's row icon, as Mail's mailbox list draws one: the glyph alone, tinted with the theme's accent.
private struct LibraryHomeRowIcon: View {
    let systemName: String
    /// Read from the environment, so a theme change redraws the glyph in the new accent.
    @Environment(\.voicemuxAppTheme) private var theme
    /// The glyph grows with the text beside it, as Mail's do.
    @ScaledMetric(relativeTo: .body) private var size = 18
    @ScaledMetric(relativeTo: .body) private var width = 26

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size))
            .foregroundStyle(theme.map(VoiceMuxAccent.color(for:)) ?? VoiceMuxAccent.fill)
            .frame(width: width)
            .accessibilityHidden(true)
    }
}

private extension SessionBackend {
    /// A session's glyph on Home, which names its backend for VoiceOver through the row's label.
    var homeRowSymbol: String {
        switch self {
        case .tmux: "rectangle.split.3x1"
        }
    }
}

/// What a server page says when it has nothing to list, or couldn't list: a glyph, one line, and the one action
/// that fixes it.
private struct ServerStateRow: View {
    let systemImage: String
    let message: String
    let messageIdentifier: String
    let actionTitle: String
    let actionIdentifier: String
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: systemImage)
                    .font(VoiceMuxFont.font(.subheadline, weight: .semibold))
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .accessibilityHidden(true)
                Text(message)
                    .font(VoiceMuxFont.subheadline)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(messageIdentifier)
            }
            Button(actionTitle, action: action)
                .font(VoiceMuxFont.font(.subheadline, weight: .semibold))
                .buttonStyle(.borderless)
                .frame(minHeight: 44, alignment: .leading)
                .accessibilityIdentifier(actionIdentifier)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.server.state")
    }
}

private struct LibraryEmptyState: View {
    let onAddServer: () -> Void

    var body: some View {
        VoiceMuxUnavailableView(
            title: "No Servers",
            systemImage: "server.rack",
            description: "Add a server to start a session."
        ) {
            LibraryEmptyAddServerButton(action: onAddServer)
        }
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .offset(y: -48)
    }
}

private struct LibraryEmptyAddServerButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Add Server", systemImage: "plus")
        }
        .fontWeight(.semibold)
        .controlSize(.large)
        .voicemuxPrimaryAction()
        .accessibilityIdentifier("library.empty.add-server")
    }
}


/// The chevron at the trailing end of a row a tap opens, drawn as a list's `NavigationLink` draws its own, so a
/// Button row and a link row side by side look alike.
private struct LibraryRowChevron: View {
    var body: some View {
        Image(systemName: "chevron.forward")
            .font(.system(.body, weight: .semibold))
            .imageScale(.small)
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }
}

private struct ActiveSessionLibraryRow: View {
    let session: ActiveTerminalSession

    @Environment(\.agentHomeHighlight) private var agentHighlight
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var isOpening: Bool {
        agentHighlight?.matches(serverID: session.target.server.id, session: session.target.workspace.sessionName) ?? false
    }

    var body: some View {
        HStack(spacing: 12) {
            LibraryHomeRowIcon(systemName: session.target.workspace.backend.homeRowSymbol)

            VStack(alignment: .leading, spacing: 4) {
                Text(session.target.workspace.sessionName)
                    .font(VoiceMuxFont.body)
                    .voicemuxRowLineLimit()
                Text(isOpening ? AgentHomeOpeningRow.subtitle(server: session.target.server.displayName) : session.target.server.displayName)
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .voicemuxRowLineLimit()
                // Beside the names at these sizes the status took the row's middle, and the names broke a letter
                // or two at a time: it goes under them.
                if dynamicTypeSize.isAccessibilitySize {
                    TerminalRuntimeStateIndicator(state: session.runtimeState)
                }
            }

            Spacer()

            if !dynamicTypeSize.isAccessibilitySize {
                TerminalRuntimeStateIndicator(state: session.runtimeState)
            }

            LibraryRowChevron()
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .modifier(AgentHomeOpeningRow(isOpening: isOpening))
    }
}

/// A Home row the agent is opening (`AgentHomeHighlight`): outlined in the agent's accent along its cell's own
/// edge, its subtitle "<server> · opening…".
struct AgentHomeOpeningRow: ViewModifier {
    static func subtitle(server: String) -> String { "\(server) \u{00B7} opening\u{2026}" }

    let isOpening: Bool

    func body(content: Content) -> some View {
        if isOpening {
            // The outline is the cell's background (`homeListRowSurface(opening:session:)`).
            content
                .accessibilityValue("Opening")
        } else {
            content
        }
    }
}

private struct SessionLibraryRow: View {
    enum SubtitleMode: Equatable {
        case serverAndLastOpened
        case lastOpenedOnly
    }

    let server: SavedServer
    let workspace: SavedWorkspace
    let runtimeState: TerminalRuntimeState?
    let subtitleMode: SubtitleMode
    /// What the server's last check found wrong with this session's backend.
    var problem: BackendProblem?

    @Environment(\.agentHomeHighlight) private var agentHighlight
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var isOpening: Bool {
        agentHighlight?.matches(serverID: server.id, session: workspace.sessionName) ?? false
    }

    /// At accessibility sizes the time joins the secondary line: trailing, it left the name a few letters a line.
    private var showsTrailingLastOpened: Bool {
        subtitleMode == .serverAndLastOpened && !dynamicTypeSize.isAccessibilitySize
    }

    var body: some View {
        HStack(spacing: 12) {
            LibraryHomeRowIcon(systemName: workspace.backend.homeRowSymbol)

            VStack(alignment: .leading, spacing: 4) {
                Text(workspace.sessionName)
                    .font(VoiceMuxFont.body)
                    .voicemuxRowLineLimit()

                subtitle
            }

            Spacer()

            if let runtimeState {
                TerminalRuntimeStateIndicator(state: runtimeState)
            } else if showsTrailingLastOpened, !isOpening, problem == nil {
                Text(SessionLastOpenedText.shortValue(for: workspace.lastOpenedAt))
                    .font(VoiceMuxFont.callout)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .lineLimit(1)
                    .fixedSize()
            }

            LibraryRowChevron()
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .modifier(AgentHomeOpeningRow(isOpening: isOpening))
    }

    @ViewBuilder
    private var subtitle: some View {
        if isOpening {
            Text(AgentHomeOpeningRow.subtitle(server: server.displayName))
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                .voicemuxRowLineLimit()
        } else if let problem {
            // Wraps rather than truncates: beside a session's state, "Set path" would be cut off.
            Text(problem.sessionRowLine(for: workspace.backend))
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(.orange)
                .lineLimit(2)
        } else {
            lastOpenedSubtitle
        }
    }

    @ViewBuilder
    private var lastOpenedSubtitle: some View {
        switch subtitleMode {
        case .serverAndLastOpened where showsTrailingLastOpened:
            // When it was opened is the row's trailing value, beside the runtime state.
            Text(server.displayName)
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                .voicemuxRowLineLimit()

        case .serverAndLastOpened:
            // One text, so it wraps as a line does rather than as two columns.
            let lastOpened = SessionLastOpenedText.value(for: workspace.lastOpenedAt)
            Text("\(server.displayName) \u{00B7} \(lastOpened)")
                .accessibilityLabel("\(server.displayName), \(lastOpened)")
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                .voicemuxRowLineLimit()

        case .lastOpenedOnly:
            SessionLastOpenedText(date: workspace.lastOpenedAt)
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                .voicemuxRowLineLimit()
        }
    }
}

private struct ServerLibraryRow: View {
    let server: SavedServer
    /// nil while the server's first list of sessions is out (`SessionReconciliation.awaitsFirstList`): the row
    /// shows no count until it is known.
    let sessionCount: Int?
    let connectedSessionCount: Int
    let latestWorkspace: SavedWorkspace?

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            LibraryHomeRowIcon(systemName: "server.rack")

            VStack(alignment: .leading, spacing: 4) {
                Text(server.displayName)
                    .font(VoiceMuxFont.body)
                    .voicemuxRowLineLimit()

                Text(server.displayAddress)
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .voicemuxRowLineLimit()
            }

            Spacer(minLength: 0)

            // The session count, as Mail counts a mailbox; VoiceOver reads the whole summary.
            if let sessionCount {
                Text("\(sessionCount)")
                    .font(VoiceMuxFont.callout)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .accessibilityLabel(
                        serverSummary(
                            sessionCount: sessionCount,
                            connectedSessionCount: connectedSessionCount,
                            latestWorkspace: nil
                        )
                    )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private func serverSummary(
    sessionCount: Int,
    connectedSessionCount: Int,
    latestWorkspace: SavedWorkspace?
) -> String {
    var parts = [
        "\(sessionCount) \(sessionCount == 1 ? "session" : "sessions")"
    ]

    if connectedSessionCount > 0 {
        parts.append("\(connectedSessionCount) connected")
    }

    if let latestWorkspace {
        parts.append("latest \(latestWorkspace.sessionName)")
    }

    return parts.joined(separator: " · ")
}

extension TerminalSettings {
    /// Settings' terminal width value: the percent, and the columns tmux gets at it when a session's screen has
    /// been measured ("150% \u{00B7} 96 columns"), else the percent alone.
    static func terminalWidthLabel(percent: Int, screenColumns: Int?) -> String {
        guard let screenColumns else { return "\(percent)%" }
        let columns = TmuxClientSizePolicy.widenedColumns(UInt32(clamping: screenColumns), percent: percent)
        return "\(percent)% \u{00B7} \(columns) columns"
    }
}

/// The settings as a server's sessions see them: each setting its tmux config can set says where its value comes
/// from, and an edit becomes this iPhone's override. The server is the session on screen's, else the one last on
/// screen, and the header can pick another whose config sets something; with none, this iPhone's settings.
private struct TerminalSettingsView: View {
    @ObservedObject private var model: VoiceMuxRootModel
    private let shortcutStore: ShortcutStore
    /// The server picked in the header for this visit; nil until one is, when the model's choice applies.
    @State private var pickedServerID: UUID?
    /// The settings shown, which follow the model's but change at once as they are edited, before the save.
    @State private var settings: TerminalSettings
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isImportingFont = false
    @State private var fontImportFailed = false
    /// Settings' Detailed Logging, which records debug lines for 24 hours (`VoiceMuxLogSettings`).
    @State private var detailedLoggingUntil = VoiceMuxLogSettings.shared.detailedUntil
    /// Settings' "Solid Backdrop Under Keyboard" experiment (`GhosttyKeyboardBackdropExperiment`).
    @AppStorage(GhosttyKeyboardBackdropExperiment.defaultsKey) private var isKeyboardBackdropSolid = false
    @Environment(\.logExportSessions) private var logExportSessions
    /// The exported log file the share sheet offers, nil when it's closed.
    @State private var exportedLogs: ExportedLogs?
    @State private var logExportFailed = false
    @State private var lastExportSummary = ""
    /// A wizard started from here: Settings presents its own, so it shows over Settings' sheet too.
    @State private var setupRun: SetupRun?

    private struct ExportedLogs: Identifiable {
        let url: URL
        var id: URL { url }
    }

    /// The terminal width's percents, as the slider takes them.
    private static let terminalWidthPercentSliderRange = Double(TerminalSettings.terminalWidthPercentRange.lowerBound)
        ... Double(TerminalSettings.terminalWidthPercentRange.upperBound)

    private static let fontContentTypes: [UTType] = ["otf", "ttf"].compactMap { UTType(filenameExtension: $0) }

    /// Opens scrolled to the agent's section, for the drawer's set-up hint.
    private let opensAtAgent: Bool

    init(
        model: VoiceMuxRootModel,
        shortcutStore: ShortcutStore,
        opensAtAgent: Bool = false
    ) {
        self.model = model
        self.shortcutStore = shortcutStore
        self.opensAtAgent = opensAtAgent
        _settings = State(initialValue: model.effectiveTerminalSettings(serverID: model.defaultTmuxInspectedServerID))
    }

    /// The servers the header can pick from: each whose tmux config applies and sets something for VoiceMux.
    private var tmuxServers: [SavedServer] {
        model.tmuxInspectableServers
    }

    /// The server whose tmux config the screen shows: the one picked, else the model's choice. A server with no
    /// `@voicemux-*` options leaves Settings as it is on every other server.
    private var tmuxServer: SavedServer? {
        let servers = tmuxServers
        if let picked = servers.first(where: { $0.id == pickedServerID }) { return picked }
        return model.defaultTmuxInspectedServerID.flatMap { id in servers.first { $0.id == id } }
    }

    /// The server whose shell history Settings speaks for: the inspected one, else the one on screen.
    private var shellHistoryServerID: UUID? {
        tmuxServer?.id ?? model.settingsServerID
    }

    /// The settings of the inspected server's sessions, or this iPhone's with none.
    private var inspectedTerminalSettings: TerminalSettings {
        model.effectiveTerminalSettings(serverID: tmuxServer?.id)
    }

    /// The header: a menu of the servers when there is more than one, else the server's name.
    @ViewBuilder
    private func tmuxServerHeader(_ server: SavedServer) -> some View {
        if tmuxServers.count > 1 {
            VoiceMuxMenuPicker(
                title: "Config from",
                selection: Binding(get: { server.id }, set: { pickedServerID = $0 }),
                valueTitle: Self.tmuxServerTitle(server)
            ) {
                ForEach(tmuxServers) { option in
                    Text(Self.tmuxServerTitle(option)).tag(option.id)
                }
            }
            .tint(.secondary)
            .accessibilityIdentifier("settings.tmux.server")
        } else {
            Text("Config from: \(Self.tmuxServerTitle(server))")
                .accessibilityIdentifier("settings.tmux.header")
        }
    }

    private static func tmuxServerTitle(_ server: SavedServer) -> String {
        "\(server.displayName) (tmux)"
    }

    /// Where `key`'s value comes from, with `Use tmux value` when this iPhone overrides the server's; it goes
    /// under the setting's control, in the control's row.
    @ViewBuilder
    private func sourceLine(_ key: TerminalSettingKey, title: String) -> some View {
        if let server = tmuxServer {
            TerminalSettingSourceLine(
                key: key,
                title: title,
                source: model.terminalSettingSource(of: key, serverID: server.id),
                tmuxValue: model.tmuxValueDescription(of: key, serverID: server.id),
                tmuxValueIsMissing: model.tmuxValueIsMissing(of: key, serverID: server.id),
                onUseTmuxValue: {
                    Task { await model.clearTerminalSettingOverride(key) }
                }
            )
        }
    }

    /// Who the settings come from, and what the server's tmux config got wrong.
    @ViewBuilder
    private var tmuxConfigSection: some View {
        if let server = tmuxServer {
            let config = model.tmuxConfigs[server.id]
            let problems = model.tmuxConfigProblems(serverID: server.id)
            Section {
                tmuxServerHeader(server)
                if config?.isNewerSchema == true {
                    Text(TmuxConfigProblemsView.newerSchemaMessage)
                        .font(VoiceMuxFont.footnote)
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("settings.tmux.newer-schema")
                }
                NavigationLink {
                    TmuxConfigProblemsView(problems: problems, isNewerSchema: config?.isNewerSchema == true)
                } label: {
                    LabeledContent("tmux config") {
                        Text(problems.isEmpty ? "No problems" : "\(problems.count)")
                            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    }
                }
                .accessibilityValue(
                    problems.isEmpty ? "No problems" : "\(problems.count) problem\(problems.count == 1 ? "" : "s")"
                )
                .accessibilityIdentifier("settings.tmuxProblems")
            } footer: {
                Text("Settings you change here stay on this iPhone and win over the server's.")
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()
        }
    }

    /// Segmented at regular sizes; a menu at accessibility sizes, where segment labels clip. The menu is the app's
    /// own, since a menu-style Picker draws its value in the system font and tint.
    @ViewBuilder
    private var themePicker: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VoiceMuxMenuPicker(
                title: "Terminal theme",
                selection: themeBinding,
                valueTitle: settings.theme.pickerTitle
            ) {
                themeOptions
            }
            .tint(.secondary)
            .accessibilityIdentifier("settings.theme")
        } else {
            Picker("Terminal theme", selection: themeBinding) {
                themeOptions
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("settings.theme")
        }
    }

    private var themeOptions: some View {
        ForEach(TerminalTheme.allCases) { theme in
            Text(theme.pickerTitle).tag(theme)
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            form.task {
                guard opensAtAgent else { return }
                // Once the sheet is up: a scroll while it still slides in is dropped.
                try? await Task.sleep(for: .milliseconds(350))
                withAnimation { proxy.scrollTo(AgentSettingsSection.scrollAnchor, anchor: UnitPoint(x: 0.5, y: 0.15)) }
            }
        }
    }

    private var setupContext: SetupContext {
        SetupContext(model: model, shortcutStore: shortcutStore, environment: VoiceMuxProcessEnvironment.current)
    }

    private func setupGroupRow(_ focus: SetupFocus) -> some View {
        SetupGroupRow(focus: focus, step: SetupStepCatalog.makeStep(focus.stepID, context: setupContext)) {
            setupRun = SetupStepCatalog.focusedRun(focus, context: setupContext)
        }
    }

    private var form: some View {
        Form {
            Section {
                SetupRunAgainRow { setupRun = SetupStepCatalog.againRun(context: setupContext) }
            }
            .homeListRowSurface()

            Section(voiceMuxHeader: "Server") {
                setupGroupRow(.server)
            }
            .homeListRowSurface()

            tmuxConfigSection

            Section {
                setupGroupRow(.terminal)

                VoiceMuxMenuPicker(
                    title: "Typeface",
                    selection: typefaceBinding,
                    valueTitle: typefaceBinding.wrappedValue?.familyName ?? Self.defaultTypefaceTitle
                ) {
                    Text(Self.defaultTypefaceTitle).tag(TerminalFontChoice?.none)
                    ForEach(settings.importedFonts, id: \.self) { font in
                        Text(font.familyName).tag(Optional(font))
                    }
                }
                .tint(.secondary)
                .accessibilityIdentifier("settings.typeface")
                .settingSourceLine(sourceLine(.font, title: "Typeface"))

                if let font = settings.font, settings.importedFonts.contains(font) {
                    Button("Remove \(font.familyName)", role: .destructive) {
                        removeImportedFont(font)
                    }
                    .accessibilityIdentifier("settings.typeface.remove")
                }

                Button("Import Font\u{2026}") {
                    isImportingFont = true
                }
                .tint(VoiceMuxAccent.fill)
                .accessibilityIdentifier("settings.typeface.import")

                Toggle("Use default size", isOn: useDefaultFontBinding)
                    .tint(VoiceMuxAccent.fill)
                    .accessibilityIdentifier("settings.use-default-font")

                Stepper(
                    value: explicitFontSizeBinding,
                    in: Double(TerminalSettings.minimumFontSize)...Double(TerminalSettings.maximumFontSize),
                    step: 1
                ) {
                    LabeledContent("Font size") {
                        Text(Int(settings.fontSize ?? TerminalSettings.defaultExplicitFontSize), format: .number)
                            .font(VoiceMuxFont.body).monospacedDigit()
                            .foregroundStyle(settings.fontSize == nil ? .secondary : .primary)
                    }
                    .accessibilityIdentifier("settings.font-size")
                }
                .disabled(settings.fontSize == nil)
                .accessibilityIdentifier("settings.font-size.stepper")
                .settingSourceLine(sourceLine(.fontSize, title: "Font size"))

                Toggle(isOn: pinchResizesTextBinding) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Pinch to resize text")
                        Text(settings.pinchResizesText
                             ? "Pinching the terminal changes its text size. Zoom panes from the menu."
                             : "Pinching the terminal zooms in and out of panes.")
                            .font(VoiceMuxFont.footnote)
                            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    }
                }
                .tint(VoiceMuxAccent.fill)
                .accessibilityIdentifier("settings.pinch-resizes-text")
            } header: {
                VoiceMuxSectionHeader("Font")
            } footer: {
                if fontImportFailed {
                    Text("That file isn't a font VoiceMux can use.")
                        .font(VoiceMuxFont.footnote)
                        .foregroundStyle(.red)
                }
            }
            .homeListRowSurface()
            .fileImporter(
                isPresented: $isImportingFont,
                allowedContentTypes: Self.fontContentTypes,
                onCompletion: handleFontImport
            )

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Terminal width")
                        Spacer()
                        Text(
                            TerminalSettings.terminalWidthLabel(
                                percent: settings.terminalWidthPercent,
                                screenColumns: model.focusedScreenColumns
                            )
                        )
                        .monospacedDigit()
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                        .accessibilityIdentifier("settings.terminal-width.value")
                    }
                    Slider(
                        value: terminalWidthPercentBinding,
                        in: Self.terminalWidthPercentSliderRange,
                        step: Double(TerminalSettings.terminalWidthPercentStep)
                    )
                    .tint(VoiceMuxAccent.fill)
                    // The title above is a separate text, so VoiceOver would read the slider unnamed.
                    .accessibilityLabel("Terminal width")
                    .accessibilityValue("\(settings.terminalWidthPercent)%")
                    .accessibilityIdentifier("settings.terminal-width")
                    HStack {
                        Text("Screen")
                        Spacer()
                        Text("2\u{00D7} screen")
                    }
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .accessibilityHidden(true)
                }
            } header: {
                VoiceMuxSectionHeader("Width")
            } footer: {
                Text(
                    "Wider than the screen, the terminal scrolls left and right, and swiping no longer switches "
                        + "windows; use the title menu to change windows. tmux sees the wider size, so programs lay "
                        + "out for it."
                )
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()

            Section(voiceMuxHeader: "Theme") {
                themePicker
                    .settingSourceLine(sourceLine(.theme, title: "Theme"))

                TerminalThemePreviewPanel(settings: settings)
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 16, trailing: 16))
            }
            .homeListRowSurface()

            Section {
                Toggle(
                    "Zoom multipane windows",
                    isOn: zoomMultipaneWindowsByDefaultBinding
                )
                .tint(VoiceMuxAccent.fill)
                .accessibilityIdentifier("settings.zoom-multipane-windows-by-default")
                .settingSourceLine(sourceLine(.zoomMultipane, title: "Zoom multipane windows"))
            } header: {
                VoiceMuxSectionHeader("Windows & Panes")
            } footer: {
                Text(
                    "tmux windows with more than one pane show one pane at a time. "
                        + "To see all of a window's panes, turn Zoom off in Panes. Other devices see "
                        + "the zoom until you end a tmux session."
                )
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()

            Section {
                Toggle("Predict typing", isOn: predictsTypingBinding)
                    .tint(VoiceMuxAccent.fill)
                    .accessibilityIdentifier("settings.predict-typing")
                    .settingSourceLine(sourceLine(.predictsTyping, title: "Predict typing"))
            } header: {
                VoiceMuxSectionHeader("Typing")
            } footer: {
                Text(
                    "On a slow connection, show what you type at the command line before the server echoes it. "
                        + "Characters not yet confirmed are underlined."
                )
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()

            Section {
                Toggle("Tall terminal", isOn: usesTallTerminalBinding)
                    .tint(VoiceMuxAccent.fill)
                    .accessibilityIdentifier("settings.tall-terminal")
            } header: {
                VoiceMuxSectionHeader("Scrolling")
            } footer: {
                Text("Keeps more rows above the screen, for smoother scrolling.")
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()

            Section {
                Toggle("Keep screen on", isOn: keepsScreenOnBinding)
                    .tint(VoiceMuxAccent.fill)
                    .accessibilityIdentifier("settings.keep-screen-on")
            } header: {
                VoiceMuxSectionHeader("Screen")
            } footer: {
                Text("While VoiceMux is open, the screen doesn't dim or lock. This uses more battery.")
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()

            Section {
                setupGroupRow(.keyboard)

                NavigationLink {
                    TerminalInputSurfaceSettingsView(
                        settings: inputSurfaceSettingsBinding,
                        config: tmuxServer.flatMap { model.tmuxConfigs[$0.id] },
                        shortcutStore: shortcutStore
                    )
                } label: {
                    Label {
                        LabeledContent("Toolbar & Composer") {
                            Text(tmuxSetsToolbar ? "tmux" : settings.toolbarKeys.compactSummary)
                                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                        }
                    } icon: {
                        Image(systemName: "keyboard.badge.ellipsis")
                            .foregroundStyle(VoiceMuxAccent.fill)
                    }
                }
                .accessibilityIdentifier("settings.toolbar-keys")
                .accessibilityValue(tmuxSetsToolbar ? "Set by tmux" : settings.toolbarKeys.summary)

                NavigationLink {
                    ShortcutsSettingsView(store: shortcutStore)
                } label: {
                    Label {
                        Text("Shortcuts")
                    } icon: {
                        Image(systemName: "keyboard")
                            .foregroundStyle(VoiceMuxAccent.fill)
                    }
                }
                .accessibilityIdentifier("settings.shortcuts")

                NavigationLink {
                    ComposerHistoryView(store: ComposerHistoryStore.shared)
                } label: {
                    Label {
                        Text("Composer History")
                    } icon: {
                        Image(systemName: "clock.arrow.circlepath")
                            .foregroundStyle(VoiceMuxAccent.fill)
                    }
                }
                .accessibilityIdentifier("settings.composer-history")

                Stepper(
                    value: shellHistoryLimitBinding,
                    in: TerminalSettings.shellHistoryLimits,
                    step: TerminalSettings.shellHistoryLimitStep
                ) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Shell History")
                            Text("Last \(settings.shellHistoryLimit) commands")
                                .font(VoiceMuxFont.footnote)
                                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                                .monospacedDigit()
                        }
                    } icon: {
                        Image(systemName: "terminal")
                            .foregroundStyle(VoiceMuxAccent.fill)
                    }
                }
                .accessibilityIdentifier("settings.shellHistoryLimit")

                // Not offered for a server whose tmux can't run the hook (before 3.2).
                if model.offersShellHistoryHookSetUp(serverID: shellHistoryServerID) {
                    NavigationLink {
                        ShellHistorySetUpView()
                    } label: {
                        Label {
                            Text(ShellHistorySetUpView.title)
                        } icon: {
                            Image(systemName: "bolt")
                                .foregroundStyle(VoiceMuxAccent.fill)
                        }
                    }
                    .accessibilityIdentifier("settings.shell-history.setup")
                }
            } header: {
                VoiceMuxSectionHeader("Keyboard")
            } footer: {
                Text("How many of the shell's recent commands the hist key and the palette list.")
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()

            // Only a phone vibrates.
            if UIDevice.current.userInterfaceIdiom == .phone {
                Section(voiceMuxHeader: "Haptics") {
                    Toggle(isOn: vibratesForBellsAndAgentsBinding) {
                        Text("Bells and agents")
                        Text("Vibrate when a program rings the bell, or an agent needs you or finishes.")
                    }
                    .tint(VoiceMuxAccent.fill)
                    .accessibilityIdentifier("settings.haptics.bells-and-agents")
                    .settingSourceLine(sourceLine(.hapticsBells, title: "Bells and agents"))

                    Toggle(isOn: vibratesForKeysAndButtonsBinding) {
                        Text("Keys and buttons")
                        Text("Vibrate when you press toolbar keys and buttons in VoiceMux.")
                    }
                    .tint(VoiceMuxAccent.fill)
                    .accessibilityIdentifier("settings.haptics.keys-and-buttons")
                    .settingSourceLine(sourceLine(.hapticsKeys, title: "Keys and buttons"))
                }
                .homeListRowSurface()
            }

            Section(voiceMuxHeader: "tmux") {
                setupGroupRow(.tmux)
            }
            .homeListRowSurface()

            AgentSettingsSection(typesFreely: agentTypesFreelyBinding, leadingRow: AnyView(setupGroupRow(.voice)))
                .id(AgentSettingsSection.scrollAnchor)

            #if DEBUG
            AgentDeveloperSection()

            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Tall screen: \(settings.tallScreenFactor, format: .number.precision(.fractionLength(1)))x")
                        .monospacedDigit()
                    Slider(
                        value: tallScreenFactorBinding,
                        in: TmuxClientSizePolicy.factorRange,
                        step: 0.5
                    )
                    .tint(VoiceMuxAccent.fill)
                    // The title above is a separate text, so VoiceOver would read the slider unnamed.
                    .accessibilityLabel("Tall screen")
                    .accessibilityIdentifier("settings.debug.tall-screen-factor")
                }
            } header: {
                VoiceMuxSectionHeader("Developer: Terminal")
            } footer: {
                Text(
                    "How many times taller than the screen tmux's screen is; 1 is the screen's own size. "
                        + "VOICEMUX_TALL_SCREEN=0 turns the tall screen off."
                )
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()
            #endif

            Section {
                Toggle("Allow older RSA host keys", isOn: allowInsecureRSAHostKeysBinding)
                    .tint(VoiceMuxAccent.fill)
                    .accessibilityIdentifier("settings.allow-insecure-rsa")
                    .accessibilityHint(
                        "Allows legacy RSA host-key signatures using SHA-1; "
                            + "host identity is still verified."
                    )
            } header: {
                VoiceMuxSectionHeader("Security")
            } footer: {
                Text(
                    "For servers that only support ssh-rsa (SHA-1). Enabling takes effect "
                        + "immediately; disabling takes effect after restarting VoiceMux."
                )
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()

            Section {
                Button("Copy Reconnect Log") {
                    UIPasteboard.general.string = VoiceMuxReconnectLog.shared.formatted()
                }
                .tint(VoiceMuxAccent.fill)
                .accessibilityIdentifier("settings.copy-reconnect-log")
                Toggle(isOn: detailedLoggingBinding) {
                    Text("Detailed Logging")
                    Text(detailedLoggingDetail)
                }
                .tint(VoiceMuxAccent.fill)
                .accessibilityIdentifier("settings.detailed-logging")
                Toggle(isOn: keyboardBackdropBinding) {
                    Text("Solid Backdrop Under Keyboard")
                    Text("Experiment: covers the terminal behind the keyboard, to compare scrolling with it on and off.")
                }
                .tint(VoiceMuxAccent.fill)
                .accessibilityIdentifier("settings.keyboard-solid-backdrop")
                Button("Export Logs") { exportLogs() }
                    .tint(VoiceMuxAccent.fill)
                    .accessibilityIdentifier("settings.export-logs")
                    // UI tests read what the last export held: its first line and whether it has the launch.
                    .accessibilityValue(VoiceMuxLogExport.exposesSummary ? lastExportSummary : "")
                Button("Clear Logs", role: .destructive) {
                    VoiceMuxLogExport.clear()
                    VoiceMuxLog.info(.settings, "logs.cleared")
                }
                .accessibilityIdentifier("settings.clear-logs")
            } header: {
                VoiceMuxSectionHeader("Diagnostics")
            } footer: {
                Text(
                    "Export Logs saves the recent logs, from this launch and those before it, to share. They name "
                        + "sessions, but never a server’s name, address or user, and never hold terminal text, typing, "
                        + "passwords, keys or tokens."
                )
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()

            Section(voiceMuxHeader: "About") {
                NavigationLink("What's New") {
                    ChangelogView()
                }
                .accessibilityIdentifier("settings.changelog")
                NavigationLink("Acknowledgements") {
                    AcknowledgementsView()
                }
                .accessibilityIdentifier("settings.acknowledgements")
            }
            .homeListRowSurface()
        }
        .libraryHomeGroupedScrollBackground()
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("settings.form")
        // On the form, like the share sheet below, and here rather than in the shell, so it shows over Settings'
        // own sheet too.
        .setupWizard($setupRun, context: setupContext, onOpenServer: { _ in setupRun = nil })
        // On the form, not a row: content inside a list can be torn down, and its sheet with it.
        .sheet(item: $exportedLogs) { logs in
            VoiceMuxShareSheet(url: logs.url)
                .ignoresSafeArea()
        }
        .alert("Couldn't export the logs", isPresented: $logExportFailed) {
            Button("OK", role: .cancel) {}
        }
        .onAppear {
            settings = inspectedTerminalSettings
            PresentationLog.screen("settings")
        }
        .onDisappear { PresentationLog.closed("settings") }
        // Another server picked: its values replace the ones shown.
        .onChange(of: tmuxServer?.id) {
            settings = inspectedTerminalSettings
        }
        .onChange(of: inspectedTerminalSettings) { previousSettings, updatedSettings in
            // An edit still saving keeps what it shows. Which keys are pinned isn't shown, and an edit doesn't
            // change them here, so they don't count.
            guard Self.shown(settings) == Self.shown(previousSettings) else { return }
            settings = updatedSettings
        }
    }

    private static let defaultTypefaceTitle = "JetBrains Mono (default)"

    private var detailedLoggingBinding: Binding<Bool> {
        Binding(
            get: { detailedLoggingUntil.map { Date() < $0 } ?? false },
            set: { on in
                VoiceMuxLogSettings.shared.setDetailed(on)
                detailedLoggingUntil = VoiceMuxLogSettings.shared.detailedUntil
                VoiceMuxLog.info(.settings, "detailedLogging.changed", ["on": on])
            }
        )
    }

    private var keyboardBackdropBinding: Binding<Bool> {
        Binding(
            get: { isKeyboardBackdropSolid },
            set: { on in GhosttyKeyboardBackdropExperiment.set(on, in: .standard) }
        )
    }

    private var detailedLoggingDetail: String {
        guard let until = detailedLoggingUntil, Date() < until else {
            return "Records more to help find a problem, for 24 hours. Never terminal text, typing or speech."
        }
        return "On until \(until.formatted(date: .omitted, time: .shortened)). Never terminal text, typing or speech."
    }

    /// Builds the export (`VoiceMuxLogExport`) and offers it in the share sheet.
    private func exportLogs() {
        do {
            let export = try VoiceMuxLogExport.make(sessions: logExportSessions())
            lastExportSummary = export.summary
            exportedLogs = ExportedLogs(url: export.url)
            VoiceMuxLog.info(.settings, "logs.exported", ["zip": export.url.pathExtension == "zip"])
        } catch {
            VoiceMuxLog.error(.settings, "logs.exportFailed", error: error)
            logExportFailed = true
        }
    }

    private static func shown(_ settings: TerminalSettings) -> TerminalSettings {
        var shown = settings
        shown.overriddenKeys = []
        return shown
    }

    /// Sets `key` and makes it this iPhone's override. Where the server's tmux config sets `key`, the value is
    /// pinned even when it is the server's own, so it stays when the server's changes.
    private func set(_ key: TerminalSettingKey, _ mutation: @escaping (inout TerminalSettings) -> Void) {
        mutation(&settings)
        let serverID = tmuxServer?.id
        let pins = model.tmuxValueDescription(of: key, serverID: serverID) != nil
        Task {
            if pins {
                await model.pinTerminalSetting(key, serverID: serverID, mutation)
            } else {
                await model.setTerminalSettingOverride(serverID: serverID, mutation)
            }
        }
    }

    /// Edits a setting only this iPhone has, which no server's tmux config sets.
    private func setDeviceOnly(_ mutation: @escaping (inout TerminalSettings) -> Void) {
        mutation(&settings)
        Task { await model.updateTerminalSettings(mutation) }
    }

    private var typefaceBinding: Binding<TerminalFontChoice?> {
        Binding(
            get: { settings.font },
            set: { value in set(.font) { $0.font = value } }
        )
    }

    private func handleFontImport(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let hasScopedAccess = url.startAccessingSecurityScopedResource()
            defer {
                if hasScopedAccess {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            let font = try CustomFontStore.shared.importFont(from: url)
            fontImportFailed = false
            settings.importedFonts.removeAll { $0.fileName == font.fileName }
            settings.importedFonts.append(font)
            settings.font = font
            // The font joins this iPhone's list before it is chosen, and choosing it is this iPhone's choice.
            Task {
                await model.updateTerminalSettings { settings in
                    settings.importedFonts.removeAll { $0.fileName == font.fileName }
                    settings.importedFonts.append(font)
                }
                await model.pinTerminalSetting(.font, serverID: tmuxServer?.id) { $0.font = font }
            }
        } catch {
            fontImportFailed = true
        }
    }

    /// Unregisters and deletes `font`, falling back to JetBrains Mono when it was the typeface.
    private func removeImportedFont(_ font: TerminalFontChoice) {
        do {
            try CustomFontStore.shared.remove(font)
        } catch {
            VoiceMuxLog.warning(.settings, "font.removeFailed", error: error)
        }
        setDeviceOnly { settings in
            if settings.font == font { settings.font = nil }
            settings.importedFonts.removeAll { $0 == font }
        }
    }

    private var useDefaultFontBinding: Binding<Bool> {
        Binding(
            get: { settings.fontSize == nil },
            set: { useDefault in
                set(.fontSize) { $0.fontSize = useDefault ? nil : TerminalSettings.defaultExplicitFontSize }
            }
        )
    }

    /// Off, the terminal's pinched size goes (`TerminalSettings.pinchedFontSize`) and it draws at Font size again.
    private var pinchResizesTextBinding: Binding<Bool> {
        Binding(
            get: { settings.pinchResizesText },
            set: { isOn in
                setDeviceOnly { settings in
                    settings.pinchResizesText = isOn
                    if !isOn { settings.pinchedFontSize = nil }
                }
            }
        )
    }

    private var explicitFontSizeBinding: Binding<Double> {
        Binding(
            get: { Double(settings.fontSize ?? TerminalSettings.defaultExplicitFontSize) },
            set: { value in set(.fontSize) { $0.fontSize = Float32(value) } }
        )
    }

    private var themeBinding: Binding<TerminalTheme> {
        Binding(
            get: { settings.theme },
            set: { value in set(.theme) { $0.theme = value } }
        )
    }

    private var allowInsecureRSAHostKeysBinding: Binding<Bool> {
        Binding(
            get: { settings.allowInsecureRSAHostKeys },
            set: { value in setDeviceOnly { $0.allowInsecureRSAHostKeys = value } }
        )
    }

    private var zoomMultipaneWindowsByDefaultBinding: Binding<Bool> {
        Binding(
            get: { settings.zoomMultipaneWindowsByDefault },
            set: { value in set(.zoomMultipane) { $0.zoomMultipaneWindowsByDefault = value } }
        )
    }

    private var keepsScreenOnBinding: Binding<Bool> {
        Binding(
            get: { settings.keepsScreenOn },
            set: { value in setDeviceOnly { $0.keepsScreenOn = value } }
        )
    }

    private var usesTallTerminalBinding: Binding<Bool> {
        Binding(
            get: { settings.usesTallTerminal },
            set: { value in setDeviceOnly { $0.usesTallTerminal = value } }
        )
    }

    private var terminalWidthPercentBinding: Binding<Double> {
        Binding(
            get: { Double(settings.terminalWidthPercent) },
            set: { value in
                let percent = Int(value.rounded())
                guard percent != settings.terminalWidthPercent else { return }
                setDeviceOnly { $0.terminalWidthPercent = percent }
            }
        )
    }

    private var shellHistoryLimitBinding: Binding<Int> {
        Binding(
            get: { settings.shellHistoryLimit },
            set: { value in setDeviceOnly { $0.shellHistoryLimit = value } }
        )
    }

    #if DEBUG
    private var tallScreenFactorBinding: Binding<Double> {
        Binding(
            get: { settings.tallScreenFactor },
            set: { value in
                guard value != settings.tallScreenFactor else { return }
                setDeviceOnly { $0.tallScreenFactor = value }
            }
        )
    }
    #endif

    private var predictsTypingBinding: Binding<Bool> {
        Binding(
            get: { settings.predictsTyping },
            set: { value in set(.predictsTyping) { $0.predictsTyping = value } }
        )
    }

    private var vibratesForBellsAndAgentsBinding: Binding<Bool> {
        Binding(
            get: { settings.vibratesForBellsAndAgents },
            set: { value in set(.hapticsBells) { $0.vibratesForBellsAndAgents = value } }
        )
    }

    private var agentTypesFreelyBinding: Binding<Bool> {
        Binding(
            get: { settings.agentTypesFreely },
            set: { value in setDeviceOnly { $0.agentTypesFreely = value } }
        )
    }

    private var vibratesForKeysAndButtonsBinding: Binding<Bool> {
        Binding(
            get: { settings.vibratesForKeysAndButtons },
            set: { value in set(.hapticsKeys) { $0.vibratesForKeysAndButtons = value } }
        )
    }

    /// Whether the inspected server sets its own toolbar, which this iPhone's toolbar keys then don't apply to.
    private var tmuxSetsToolbar: Bool {
        tmuxServer.flatMap { model.tmuxConfigs[$0.id] }?.definesAny(.toolbar) == true
    }

    /// The toolbar's and composer row's lists, which only this iPhone has: an edit saves just those.
    private var inputSurfaceSettingsBinding: Binding<TerminalSettings> {
        Binding(
            get: { settings },
            set: { value in
                setDeviceOnly {
                    $0.toolbarKeys = value.toolbarKeys
                    $0.toolbarAdditions = value.toolbarAdditions
                    $0.composerAdditions = value.composerAdditions
                    $0.composerBase = value.composerBase
                }
            }
        )
    }
}

/// Settings' Toolbar & Composer. For the toolbar or the composer row: this iPhone's own list, used where the
/// server's tmux config sets none of that kind, and each app profile, whose page shows the server's items and what
/// this iPhone adds after them.
private struct TerminalInputSurfaceSettingsView: View {
    @Binding var settings: TerminalSettings
    /// The tmux config of the server Settings shows, while it applies.
    let config: TmuxVoiceMuxConfig?
    @ObservedObject var shortcutStore: ShortcutStore
    @State private var kind: TmuxInputSurfaceKind = .toolbar

    private var tmuxSetsKind: Bool { config?.definesAny(kind) == true }

    var body: some View {
        Form {
            Section {
                Picker("Show", selection: $kind) {
                    Text("Toolbar").tag(TmuxInputSurfaceKind.toolbar)
                    Text("Composer").tag(TmuxInputSurfaceKind.composer)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("settings.inputs.kind")
            }
            .homeListRowSurface()

            if !tmuxSetsKind {
                switch kind {
                case .toolbar: toolbarBaseSections
                case .composer: composerBaseSections
                }
            }

            Section {
                ForEach(profiles, id: \.self) { profile in
                    profileLink(profile, title: profile)
                }
                profileLink(InputSurfaceResolver.everyProfile, title: "All apps")
            } header: {
                VoiceMuxSectionHeader("Apps")
            } footer: {
                Text(
                    tmuxSetsKind
                        ? "This server's tmux config sets the \(kindName) for each app. Add items after its own here."
                        : "Add items for one app, or for all apps, after the list above."
                )
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()
        }
        .libraryHomeGroupedScrollBackground()
        .navigationTitle("Toolbar & Composer")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton().accessibilityIdentifier("settings.toolbar-keys.edit") }
        .accessibilityIdentifier("settings.toolbar-keys.form")
    }

    private var kindName: String { kind == .toolbar ? "toolbar" : "composer row" }

    private var profiles: [String] {
        InputSurfaceResolver.settingsProfiles(kind: kind, config: config, settings: settings)
    }

    private func profileLink(_ profile: String, title: String) -> some View {
        let added = (kind == .toolbar ? settings.toolbarAdditions : settings.composerAdditions)[profile] ?? []
        let tmuxCount = profile == InputSurfaceResolver.everyProfile
            ? 0
            : InputSurfaceResolver.tmuxItems(kind: kind, profile: profile, config: config, settings: settings).count
        return NavigationLink {
            TerminalInputProfileSettingsView(
                kind: kind, profile: profile, title: title, settings: $settings, config: config,
                shortcutStore: shortcutStore
            )
        } label: {
            LabeledContent(title) {
                Text(Self.countSummary(tmux: tmuxCount, added: added.count))
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
        }
        .accessibilityIdentifier("settings.inputs.profile.\(TerminalInputProfileSettingsView.identifier(profile))")
    }

    private static func countSummary(tmux: Int, added: Int) -> String {
        [tmux > 0 ? "\(tmux) from tmux" : nil, added > 0 ? "\(added) added" : nil]
            .compactMap(\.self).joined(separator: ", ")
    }

    private var baseHeader: String {
        "This iPhone (used when tmux sets no \(kindName))"
    }

    @ViewBuilder
    private var toolbarBaseSections: some View {
        Section {
            ForEach(settings.toolbarKeys.values.indices, id: \.self) { index in
                toolbarKeyPicker(index: index)
                    .deleteDisabled(settings.toolbarKeys.count == 1)
            }
            .onDelete { settings.toolbarKeys.remove(atOffsets: $0) }
            .onMove { settings.toolbarKeys.move(fromOffsets: $0, toOffset: $1) }

            NavigationLink {
                TerminalToolbarKeyAddView { settings.toolbarKeys.append($0) }
            } label: {
                Label {
                    Text("Add Key")
                } icon: {
                    Image(systemName: "plus")
                        .foregroundStyle(VoiceMuxAccent.fill)
                }
            }
            .accessibilityIdentifier("settings.toolbar-keys.add")
        } header: {
            VoiceMuxSectionHeader(baseHeader)
        } footer: {
            Text(
                "The toolbar shows as many keys as fit; swipe it for the rest. Touch and hold the first key "
                    + "on show to open Shortcuts."
            )
            .font(VoiceMuxFont.footnote)
            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
        }
        .homeListRowSurface()

        if settings.toolbarKeys != .default {
            Section {
                Button("Reset to Defaults") {
                    settings.toolbarKeys = .default
                }
                .accessibilityIdentifier("settings.toolbar-keys.reset")
            }
            .homeListRowSurface()
        }
    }

    @ViewBuilder
    private var composerBaseSections: some View {
        DeviceInputItemsSection(
            items: $settings.composerBase,
            shortcutStore: shortcutStore,
            header: baseHeader,
            footer: "Shown in the composer's button row under the text field, after +. It starts empty.",
            identifier: "settings.inputs.composer.base"
        )

        if !settings.composerBase.isEmpty {
            Section {
                Button("Reset to Defaults") {
                    settings.composerBase = []
                }
                .accessibilityIdentifier("settings.inputs.composer.base.reset")
            }
            .homeListRowSurface()
        }
    }

    private func toolbarKeyPicker(index: Int) -> some View {
        Picker("Key \(index + 1)", selection: binding(index: index)) {
            Section(voiceMuxHeader: "Modifiers") {
                ForEach(TerminalToolbarKey.modifierKeys, id: \.self) { key in
                    Text(key.settingsTitle).tag(key)
                }
            }
            Section(voiceMuxHeader: "Keys") {
                ForEach(TerminalToolbarKey.sendingKeys, id: \.self) { key in
                    Text(key.settingsTitle).tag(key)
                }
            }
        }
        .pickerStyle(.navigationLink)
        .accessibilityIdentifier("settings.toolbar-keys.slot.\(index)")
    }

    private func binding(index: Int) -> Binding<TerminalToolbarKey> {
        Binding(
            get: { settings.toolbarKeys.values.indices.contains(index) ? settings.toolbarKeys[index] : .escape },
            set: { value in
                guard settings.toolbarKeys.values.indices.contains(index) else { return }
                settings.toolbarKeys[index] = value
            }
        )
    }
}

/// One app profile of the toolbar or composer row: the server's tmux items, read-only, then what this iPhone
/// adds after them.
private struct TerminalInputProfileSettingsView: View {
    let kind: TmuxInputSurfaceKind
    /// The profile name, or `"*"` for every app.
    let profile: String
    let title: String
    @Binding var settings: TerminalSettings
    let config: TmuxVoiceMuxConfig?
    @ObservedObject var shortcutStore: ShortcutStore

    /// The profile's part of accessibility identifiers: `all` for every app.
    static func identifier(_ profile: String) -> String {
        profile == InputSurfaceResolver.everyProfile ? "all" : profile
    }

    private var kindID: String { kind == .toolbar ? "toolbar" : "composer" }
    private var identifierPrefix: String { "settings.inputs.\(kindID).\(Self.identifier(profile))" }
    private var isEveryProfile: Bool { profile == InputSurfaceResolver.everyProfile }

    private var tmuxItems: [InputSurfaceItem] {
        guard !isEveryProfile else { return [] }
        return InputSurfaceResolver.tmuxItems(kind: kind, profile: profile, config: config, settings: settings)
    }

    var body: some View {
        Form {
            if !isEveryProfile, config?.definesAny(kind) == true {
                Section {
                    ForEach(Array(tmuxItems.enumerated()), id: \.element.id) { index, item in
                        tmuxItemRow(item)
                            .accessibilityIdentifier("\(identifierPrefix).tmux.\(index)")
                    }
                } header: {
                    VoiceMuxSectionHeader("From tmux")
                } footer: {
                    Text(tmuxFooter)
                        .font(VoiceMuxFont.footnote)
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                }
                .homeListRowSurface()
            }

            DeviceInputItemsSection(
                items: additions,
                shortcutStore: shortcutStore,
                header: "Added on this iPhone",
                footer: additionsFooter,
                identifier: identifierPrefix
            )
        }
        .libraryHomeGroupedScrollBackground()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
    }

    /// An alias opens its detail, with the exact text it sends; a menu lists its aliases.
    @ViewBuilder
    private func tmuxItemRow(_ item: InputSurfaceItem) -> some View {
        switch item.action {
        case .alias(let alias):
            NavigationLink { TmuxAliasDetailView(alias: alias) } label: { TmuxInputItemRow(item: item) }
        case .menu(let menu):
            NavigationLink { TmuxAliasListView(title: menu.label, aliases: menu.aliases) } label: {
                TmuxInputItemRow(item: item)
            }
        case .key, .shortcut:
            TmuxInputItemRow(item: item)
        }
    }

    private var additionsFooter: String {
        if isEveryProfile { return "Added after each app's own items, on every server." }
        // Without a From tmux section above, the list these follow is this iPhone's own.
        guard config?.definesAny(kind) == true else { return "Added after this iPhone's list, on every server." }
        return "Added after the items above, on every server."
    }

    private var tmuxFooter: String {
        let lists = (kind == .toolbar ? config?.toolbars : config?.composers) ?? [:]
        if lists[profile] != nil { return "Set in this server's tmux config." }
        if profile == InputSurfaceResolver.defaultProfile {
            return "tmux sets no default list, so apps without their own list get no tmux items."
        }
        if lists[InputSurfaceResolver.defaultProfile] != nil {
            return "tmux sets no list for \(profile), so its default list applies."
        }
        return "tmux sets no list for \(profile) or default, so none applies."
    }

    private var additions: Binding<[DeviceInputItem]> {
        let keyPath: WritableKeyPath<TerminalSettings, [String: [DeviceInputItem]]> =
            kind == .toolbar ? \.toolbarAdditions : \.composerAdditions
        let profile = profile
        return Binding(
            get: { settings[keyPath: keyPath][profile] ?? [] },
            set: { items in settings[keyPath: keyPath][profile] = items.isEmpty ? nil : items }
        )
    }
}

/// An item of the server's toolbar or composer list: its label and what it is, marked tmux.
private struct TmuxInputItemRow: View {
    let item: InputSurfaceItem

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.label)
                    .font(VoiceMuxFont.body)
                Text(kindDescription)
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            Spacer(minLength: 0)
            Text("tmux")
                .font(VoiceMuxFont.font(.caption2, weight: .bold))
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .overlay(Capsule().stroke(Color.secondary.opacity(0.5), lineWidth: 1))
        }
        .accessibilityElement(children: .combine)
    }

    private var kindDescription: String {
        switch item.action {
        case .key(let key): key.settingsTitle
        case .alias(let alias):
            switch alias.action {
            case .send: "Alias: sends keys"
            case .insert: "Alias: inserts text"
            }
        case .menu(let menu): "Menu of \(menu.aliases.count)"
        case .shortcut(let shortcut): shortcut.title
        }
    }
}

/// This iPhone's items for a toolbar or composer list: built-in keys and its shortcuts, added, reordered and
/// deleted here.
private struct DeviceInputItemsSection: View {
    @Binding var items: [DeviceInputItem]
    @ObservedObject var shortcutStore: ShortcutStore
    let header: String
    let footer: String
    /// Prefixes the rows' (`.added.<index>`) and the add button's (`.add`) accessibility identifiers.
    let identifier: String

    var body: some View {
        Section {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(title(of: item))
                        .font(VoiceMuxFont.body)
                    Text(kindDescription(of: item))
                        .font(VoiceMuxFont.footnote)
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("\(identifier).added.\(index)")
            }
            .onDelete { items.remove(atOffsets: $0) }
            .onMove { items.move(fromOffsets: $0, toOffset: $1) }

            NavigationLink {
                DeviceInputItemAddView(shortcutStore: shortcutStore) { items.append($0) }
            } label: {
                Label {
                    Text("Add")
                } icon: {
                    Image(systemName: "plus")
                        .foregroundStyle(VoiceMuxAccent.fill)
                }
            }
            .accessibilityIdentifier("\(identifier).add")
        } header: {
            VoiceMuxSectionHeader(header)
        } footer: {
            Text(footer)
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
        }
        .homeListRowSurface()
    }

    private func title(of item: DeviceInputItem) -> String {
        switch item {
        case .key(let key): key.settingsTitle
        case .shortcut(let id): shortcutStore.snapshot.shortcuts.first { $0.id == id }?.title ?? "Deleted shortcut"
        }
    }

    private func kindDescription(of item: DeviceInputItem) -> String {
        switch item {
        case .key: "Key"
        case .shortcut(let id):
            shortcutStore.snapshot.shortcuts.contains { $0.id == id } ? "Shortcut" : "Not shown until you delete it"
        }
    }
}

/// Every key the toolbar can hold, and this iPhone's shortcuts; choosing one adds it and goes back.
private struct DeviceInputItemAddView: View {
    @ObservedObject var shortcutStore: ShortcutStore
    let add: (DeviceInputItem) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            keySection("Modifiers", TerminalToolbarKey.modifierKeys)
            keySection("Keys", TerminalToolbarKey.sendingKeys)
            ForEach(shortcutStore.snapshot.orderedCollections) { collection in
                let shortcuts = shortcutStore.snapshot.shortcuts(in: collection.id)
                if !shortcuts.isEmpty {
                    Section(voiceMuxHeader: collection.title) {
                        ForEach(shortcuts) { shortcut in
                            choice(shortcut.title, .shortcut(shortcut.id))
                                .accessibilityIdentifier("settings.inputs.add.shortcut.\(shortcut.id.uuidString)")
                        }
                    }
                    .homeListRowSurface()
                }
            }
        }
        .libraryHomeGroupedScrollBackground()
        .navigationTitle("Add")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func keySection(_ title: String, _ keys: [TerminalToolbarKey]) -> some View {
        Section(voiceMuxHeader: title) {
            ForEach(keys, id: \.self) { key in
                choice(key.settingsTitle, .key(key))
                    .accessibilityIdentifier("settings.inputs.add.key.\(key.rawValue)")
            }
        }
        .homeListRowSurface()
    }

    private func choice(_ title: String, _ item: DeviceInputItem) -> some View {
        Button(title) {
            add(item)
            dismiss()
        }
        .foregroundStyle(.primary)
    }
}

/// Every key the toolbar can hold; choosing one adds it to the end and goes back.
private struct TerminalToolbarKeyAddView: View {
    let add: (TerminalToolbarKey) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            section("Modifiers", TerminalToolbarKey.modifierKeys)
            section("Keys", TerminalToolbarKey.sendingKeys)
        }
        .libraryHomeGroupedScrollBackground()
        .navigationTitle("Add Key")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func section(_ title: String, _ keys: [TerminalToolbarKey]) -> some View {
        Section(voiceMuxHeader: title) {
            ForEach(keys, id: \.self) { key in
                Button(key.settingsTitle) {
                    add(key)
                    dismiss()
                }
                .foregroundStyle(.primary)
                .accessibilityIdentifier("settings.toolbar-keys.add.\(key.rawValue)")
            }
        }
        .homeListRowSurface()
    }
}

private struct TerminalThemePreviewPanel: View {
    @StateObject private var renderer = TerminalThemePreviewRenderer()
    @Environment(\.displayScale) private var displayScale

    let settings: TerminalSettings

    private let previewHeight: CGFloat = 132

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Preview")
                    .font(VoiceMuxFont.headline)

                Spacer()

                Text(settings.theme.displayName)
                    .font(VoiceMuxFont.subheadline)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }

            GeometryReader { proxy in
                let pointSize = CGSize(
                    width: max(proxy.size.width, 1),
                    height: previewHeight
                )

                TerminalThemePreviewSurface(
                    state: renderer.state,
                    settings: settings
                )
                .task(id: renderTaskID(pointSize: pointSize)) {
                    renderer.render(
                        settings: settings,
                        pointSize: pointSize,
                        scale: displayScale
                    )
                }
            }
            .frame(height: previewHeight)
        }
        .accessibilityIdentifier("settings.theme.preview")
    }

    private func renderTaskID(pointSize: CGSize) -> String {
        [
            settings.theme.id,
            settings.fontSize.map { String($0) } ?? "default",
            String(Int(pointSize.width.rounded(.down))),
            String(Int(pointSize.height.rounded(.down))),
            String(Int(displayScale.rounded(.toNearestOrAwayFromZero))),
        ].joined(separator: ":")
    }
}

private struct TerminalThemePreviewSurface: View {
    let state: TerminalThemePreviewRenderer.State
    let settings: TerminalSettings

    var body: some View {
        ZStack {
            Color(uiColor: settings.theme.terminalBackgroundUIColor)

            switch state {
            case .idle:
                ProgressView()
                    .controlSize(.small)

            case .ready(let content):
                TerminalThemePreviewContentView(content: content)
                    .id(ObjectIdentifier(content))

            case .failed:
                Label("Preview unavailable", systemImage: "exclamationmark.triangle")
                    .font(VoiceMuxFont.caption)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.primary.opacity(0.12), lineWidth: 1)
        }
    }
}

private struct SSHPublicKeyInstallRequest: Identifiable {
    let id = UUID()
    let draft: TmuxConnectionDraft
    let target: SSHPublicKeyInstallTarget
    let setupSessionID: UUID
}

/// What a private key action row shows once its action has run.
private struct PrivateKeyActionOutcome {
    let message: String
    let systemImage: String
    let style: AnyShapeStyle
    let accessibilityIdentifier: String
}

struct ConnectionSetupView: View {
    let draft: TmuxConnectionDraft
    let validation: TmuxConnectionDraftValidation
    let mode: VoiceMuxRootModel.SetupMode
    let setupSessionID: UUID?
    let isActionInProgress: Bool
    let showsServerSummaryForNewSession: Bool
    /// What the server's last check found wrong with each backend whose executable the draft still names as
    /// checked: each path says it, and New Session says it for the kind chosen.
    let backendProblems: [SessionBackend: BackendProblem]
    /// Where the server's last check found each backend's program, for the backends the draft still names as
    /// checked: a path left on Automatic says it.
    let foundExecutables: [SessionBackend: String]
    /// Advanced starts open, on the paths, when the server page shows a backend's problem. A backend missing
    /// from a server where none of its sessions is saved leaves it closed.
    let opensAdvanced: Bool
    /// The sheet is closing, so the secure fields show empty. iOS offers to
    /// save the password in a secure field that is still filled when its
    /// sheet closes, and VoiceMux keeps server secrets in its own Keychain only.
    let isClosing: Bool
    let onChange: ((inout TmuxConnectionDraft) -> Void) -> Void
    let onConnect: () -> Void
    let publicKeyInstallTarget: (
        TmuxConnectionDraft
    ) throws -> SSHPublicKeyInstallTarget
    let preflightPublicKeyInstallation: @MainActor (
        TmuxConnectionDraft
    ) async throws -> SSHPublicKeyPreflightOutcome
    let appendPublicKey: @MainActor (TmuxConnectionDraft, String) async throws -> Void
    let verifyPublicKeyInstallation: @MainActor (TmuxConnectionDraft) async throws -> Void
    let trustSetupHostKey: @MainActor (SSHHostKeyTrustChallenge) throws -> Void

    enum Field: Hashable {
        case displayName
        case host
        case port
        case username
        case tmuxExecutablePath
        case password
        case privateKeyPassphrase
        case sessionName
    }

    @State private var privateKeyImportError: String?
    @State private var publicKeyCopyMessage: String?
    @State private var publicKeyInstallRequest: SSHPublicKeyInstallRequest?
    @State private var publicKeyInstallConfirmation: SSHPublicKeyInstallConfirmation?
    @State private var isAdvancedExpanded = false
    @FocusState private var focusedField: Field?
    @State private var hasFocusedOnOpen = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ScrollViewReader { proxy in
            Form(content: {
                if showsEditableServerFields {
                    Section {
                        textInputRow(
                            title: "Name",
                            placeholder: "Required",
                            keyPath: \.displayName,
                            field: .displayName,
                            validationMessage: validation.displayName,
                            textInputAutocapitalization: .never,
                            autocorrectionDisabled: false,
                            accessibilityIdentifier: "connection.name"
                        )

                        textInputRow(
                            title: "IP or Hostname",
                            placeholder: "Required",
                            keyPath: \.host,
                            field: .host,
                            validationMessage: validation.host,
                            keyboardType: .URL,
                            accessibilityIdentifier: "connection.host"
                        )

                        textInputRow(
                            title: "Port",
                            placeholder: "22",
                            keyPath: \.port,
                            field: .port,
                            validationMessage: validation.port,
                            keyboardType: .numbersAndPunctuation,
                            accessibilityIdentifier: "connection.port"
                        )

                        textInputRow(
                            title: "User",
                            placeholder: "Required",
                            keyPath: \.username,
                            field: .username,
                            validationMessage: validation.username,
                            submitLabel: nextField(after: .username) == nil ? .go : .next,
                            accessibilityIdentifier: "connection.username"
                        )

                    } header: {
                        VoiceMuxSectionHeader("Server")
                    } footer: {
                        if let serverSectionFooter {
                            Text(serverSectionFooter)
                                .font(VoiceMuxFont.footnote)
                                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                                .accessibilityIdentifier("connection.server.footer")
                        }
                    }
                    .connectionSetupListRowSurface()
                }

                if showsServerSummary {
                    Section(voiceMuxHeader: "Server") {
                        ConnectionServerSummaryRow(draft: draft)
                    }
                    .connectionSetupListRowSurface()
                }

                if showsAuthenticationFields {
                    Section {
                        authenticationMethodPicker

                        switch draft.authenticationKind {
                        case .password:
                            passwordInputRow(validationMessage: validation.password)
                        case .privateKey:
                            privateKeyInputRows()
                        case .none:
                            tailscaleAuthenticationRow()
                        }
                    } header: {
                        VoiceMuxSectionHeader("Authentication")
                    }
                    .connectionSetupListRowSurface()
                }

                if showsEditableServerFields {
                    Section {
                        Toggle("Use this server's tmux config", isOn: usesTmuxConfigBinding)
                            .tint(VoiceMuxAccent.fill)
                            .accessibilityIdentifier("server.usesTmuxConfig")
                    } footer: {
                        Text(
                            "Theme, font and other settings from the server's @voicemux tmux options. "
                                + "What you change in Settings on this iPhone still wins."
                        )
                            .font(VoiceMuxFont.footnote)
                            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    }
                    .connectionSetupListRowSurface()

                    Section {
                        advancedToggleRow
                        if isAdvancedShown {
                            tmuxExecutableInputRow()
                                .id(Self.advancedPathRowID)
                        }
                    } footer: {
                        if isAdvancedShown {
                            Text("Leave the path empty to find it automatically.")
                                .font(VoiceMuxFont.footnote)
                                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                        }
                    }
                    .connectionSetupListRowSurface()
                } else if showsSessionFields {
                    Section {
                        sessionNameInputRow(title: "Name")
                    } header: {
                        VoiceMuxSectionHeader("Session")
                    } footer: {
                        Text(sessionSectionFooter)
                            .font(VoiceMuxFont.footnote)
                            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    }
                    .connectionSetupListRowSurface()
                }
            })
            // Advanced opens below the fold, the keyboard gone: its path is brought into view.
            .onChange(of: isAdvancedShown) { _, isShown in
                guard isShown else { return }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(250))
                    withAnimation { proxy.scrollTo(Self.advancedPathRowID, anchor: .bottom) }
                }
            }
        }
        .disabled(isActionInProgress)
        .connectionSetupChrome(usesLibraryChrome: showsEditableServerFields)
        .onAppear {
            if opensAdvanced {
                isAdvancedExpanded = true
            }
            // A new server or session starts with typing, so its first field takes the keyboard, once: coming
            // back from a screen it pushed (Install on Server) leaves the focus where the user put it.
            if !hasFocusedOnOpen, let firstField = fieldFocusedOnOpen {
                hasFocusedOnOpen = true
                focusedField = firstField
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    submitIfPossible()
                } label: {
                    if isActionInProgress {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text(primaryActionTitle)
                    }
                }
                .formConfirmationStyle()
                .disabled(!canSubmit || isActionInProgress)
                .accessibilityIdentifier("connection.save")
            }
        }
        .fileImporter(
            isPresented: $isPrivateKeyImporterPresented,
            allowedContentTypes: [.item],
            allowsMultipleSelection: false,
            onCompletion: handlePrivateKeyImport
        )
        .navigationDestination(isPresented: publicKeyInstallIsPresented) {
            if let request = publicKeyInstallRequest {
                SSHPublicKeyInstallSheet(
                    draft: request.draft,
                    target: request.target,
                    setupSessionID: request.setupSessionID,
                    onPreflight: preflightPublicKeyInstallation,
                    onAppend: appendPublicKey,
                    onVerify: verifyPublicKeyInstallation,
                    onTrustHostKey: trustSetupHostKey,
                    onSuccess: { completion in
                        acceptPublicKeyInstallCompletion(completion)
                        publicKeyInstallRequest = nil
                    }
                )
            }
        }
    }

    @State private var isPrivateKeyImporterPresented = false

    private var publicKeyInstallIsPresented: Binding<Bool> {
        Binding(
            get: { publicKeyInstallRequest != nil },
            set: { isPresented in
                if !isPresented {
                    publicKeyInstallRequest = nil
                }
            }
        )
    }

    private func advance(from field: Field) {
        if let next = nextField(after: field) {
            focusedField = next
        } else {
            focusedField = nil
            submitIfPossible()
        }
    }

    private func nextField(after field: Field) -> Field? {
        switch field {
        case .displayName:
            return .host
        case .host:
            return .port
        case .port:
            return .username
        case .username:
            if showsAuthenticationFields {
                switch draft.authenticationKind {
                case .password:
                    return .password
                case .privateKey where shouldShowPrivateKeyPassphrase:
                    return .privateKeyPassphrase
                case .privateKey, .none:
                    break
                }
            }
            return fieldAfterAuthentication
        case .password, .privateKeyPassphrase:
            return fieldAfterAuthentication
        case .tmuxExecutablePath:
            return showsSessionFields ? .sessionName : nil
        case .sessionName:
            return nil
        }
    }

    /// The path field is hidden while Advanced is collapsed, so Next skips it.
    private var fieldAfterAuthentication: Field? {
        if showsEditableServerFields && isAdvancedShown { return .tmuxExecutablePath }
        return showsSessionFields ? .sessionName : nil
    }

    /// Save stays disabled while a path is invalid, so the paths are checked as
    /// they are typed and Advanced can't hide a problem.
    private var tmuxExecutablePathMessage: String? {
        validation.tmuxExecutablePath
            ?? TmuxConnectionDraftValidator.executablePathProblem(draft.tmuxExecutablePath)
    }

    private var sessionNameMessage: String? {
        validation.sessionName
    }

    private var hasExecutablePathProblem: Bool {
        tmuxExecutablePathMessage != nil
    }

    private var isAdvancedShown: Bool {
        isAdvancedExpanded || hasExecutablePathProblem
    }

    /// Opens and closes Advanced. Its fields follow as rows of the same section, lined up with the form's other
    /// fields; a disclosure group would indent them as if they were nested.
    private var advancedToggleRow: some View {
        Button {
            // The keyboard goes, so what opens isn't under it; `body` scrolls it into view.
            releaseKeyboard()
            withAnimation {
                // A collapse is ignored while a path's problem holds Advanced open, so correcting the
                // path doesn't close it mid-edit.
                isAdvancedExpanded = !isAdvancedShown || hasExecutablePathProblem
            }
        } label: {
            HStack {
                Text("Advanced")
                Spacer()
                Image(systemName: "chevron.right")
                    .font(VoiceMuxFont.font(.footnote, weight: .bold))
                    .rotationEffect(.degrees(isAdvancedShown ? 90 : 0))
            }
            .foregroundStyle(Color.primary)
            .contentShape(Rectangle())
        }
        .accessibilityValue(isAdvancedShown ? "Expanded" : "Collapsed")
    }

    private func submitIfPossible() {
        guard canSubmit else {
            Haptic.error()
            return
        }
        Haptic.tap()
        dismissKeyboard()
        onConnect()
    }

    private var canSubmit: Bool {
        switch mode {
        case .newServer:
            if case .valid = TmuxConnectionDraftValidator.validateServer(
                draft,
                existingServerID: nil
            ) {
                return true
            }
            return false

        case .newWorkspace(let serverID):
            if case .valid = TmuxConnectionDraftValidator.validateWorkspace(
                draft,
                serverID: serverID,
                existingWorkspaceID: nil
            ) {
                return true
            }
            return false

        case .editServer(let serverID, _, _):
            if case .valid = TmuxConnectionDraftValidator.validateServer(
                draft,
                existingServerID: serverID
            ) {
                return true
            }
            return false

        case .editWorkspace(let serverID, let workspaceID):
            if case .valid = TmuxConnectionDraftValidator.validateWorkspace(
                draft,
                serverID: serverID,
                existingWorkspaceID: workspaceID
            ) {
                return true
            }
            return false
        }
    }

    /// The field a new server or session form focuses when it opens. Editing leaves the keyboard down, since a
    /// change can be anywhere in the form.
    private var fieldFocusedOnOpen: Field? {
        switch mode {
        case .newServer:
            .displayName
        case .newWorkspace:
            .sessionName
        case .editServer, .editWorkspace:
            nil
        }
    }

    private var existingServerID: SavedServer.ID? {
        switch mode {
        case .newServer:
            return nil
        case .newWorkspace(let id):
            return id
        case .editServer(let id, _, _):
            return id
        case .editWorkspace(let id, _):
            return id
        }
    }

    private var existingWorkspaceID: SavedWorkspace.ID? {
        switch mode {
        case .newServer, .newWorkspace:
            return nil
        case .editServer(_, let reconnectWorkspaceID, _):
            return reconnectWorkspaceID
        case .editWorkspace(_, let id):
            return id
        }
    }

    private var navigationTitle: String {
        switch mode {
        case .newServer:
            "New Server"
        case .newWorkspace:
            "New Session"
        case .editServer:
            "Edit Server"
        case .editWorkspace:
            "Edit Session"
        }
    }

    private var showsEditableServerFields: Bool {
        switch mode {
        case .newServer, .editServer:
            true
        case .newWorkspace, .editWorkspace:
            false
        }
    }

    private var showsServerSummary: Bool {
        switch mode {
        case .newServer, .editServer:
            false
        case .newWorkspace:
            showsServerSummaryForNewSession
        case .editWorkspace:
            true
        }
    }

    private var showsAuthenticationFields: Bool {
        switch mode {
        case .newServer, .editServer:
            true
        case .newWorkspace, .editWorkspace:
            false
        }
    }

    private var showsSessionFields: Bool {
        switch mode {
        case .newWorkspace, .editWorkspace:
            true
        case .newServer, .editServer:
            false
        }
    }

    /// What the server still needs while Add or Save is disabled; once it can be saved, what saving changes.
    private var serverSectionFooter: String? {
        switch mode {
        case .newServer:
            isClosing ? nil : TmuxConnectionDraftValidator.serverSubmitHint(draft)
        case .editServer:
            (isClosing ? nil : TmuxConnectionDraftValidator.serverSubmitHint(draft))
                ?? "Changes apply the next time you connect."
        case .newWorkspace, .editWorkspace:
            nil
        }
    }

    private var sessionSectionFooter: String {
        switch mode {
        case .newWorkspace:
            let naming = "Names a tmux session on this server. Reuse a name to attach to an existing session."
            guard let problem = backendProblems[draft.backend] else { return naming }
            let note = [problem.message(for: draft.backend), problem.detail].compactMap { $0 }
            return note.joined(separator: "\n") + "\n\n" + naming
        case .editWorkspace:
            return "Renaming applies the next time you connect."
        case .newServer, .editServer:
            return ""
        }
    }

    private func textInputRow(
        title: String,
        placeholder: String,
        keyPath: WritableKeyPath<TmuxConnectionDraft, String>,
        field: Field,
        validationMessage: String?,
        textInputAutocapitalization: TextInputAutocapitalization = .never,
        autocorrectionDisabled: Bool = true,
        keyboardType: UIKeyboardType = .default,
        submitLabel: SubmitLabel = .next,
        note: FieldNote? = nil,
        accessibilityIdentifier: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(VoiceMuxFont.font(.footnote, weight: .semibold))
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)

            HStack(spacing: 8) {
                TextField(placeholder, text: binding(for: keyPath), prompt: VoiceMuxAppPalette.placeholderText(placeholder))
                    .textInputAutocapitalization(textInputAutocapitalization)
                    .autocorrectionDisabled(autocorrectionDisabled)
                    .keyboardType(keyboardType)
                    .font(VoiceMuxFont.body)
                    .multilineTextAlignment(.leading)
                    .focused($focusedField, equals: field)
                    .submitLabel(submitLabel)
                    .onSubmit { advance(from: field) }
                    .accessibilityLabel(title)
                    .accessibilityIdentifier(accessibilityIdentifier)

                // The system text field's clear button, which SwiftUI's TextField doesn't offer.
                if focusedField == field && !draft[keyPath: keyPath].isEmpty {
                    Button {
                        binding(for: keyPath).wrappedValue = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear")
                    .accessibilityIdentifier("\(accessibilityIdentifier).clear")
                }
            }

            fieldValidationMessage(validationMessage)
            if validationMessage == nil, let note {
                VStack(alignment: .leading, spacing: 2) {
                    Text(note.text)
                        .accessibilityIdentifier("\(accessibilityIdentifier).note")
                    if let detail = note.detail {
                        Text(detail)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("\(accessibilityIdentifier).note.detail")
                    }
                }
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture {
            focusedField = field
        }
    }

    /// A line under a field, and the server's own words under it.
    private struct FieldNote {
        let text: String
        var detail: String?
    }

    /// Under a backend's path: what the server's last check found wrong there, or, on Automatic, where it
    /// found the program.
    private func executablePathNote(for backend: SessionBackend, path: String) -> FieldNote? {
        if let problem = backendProblems[backend] {
            return FieldNote(text: problem.pathNote(for: backend), detail: problem.detail)
        }
        guard path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let found = foundExecutables[backend]
        else {
            return nil
        }
        return FieldNote(text: "Using \(found)")
    }

    static let advancedPathRowID = "connection.advanced.path"

    /// A tap on a control rather than a field takes the keyboard down, so what it shows isn't under it.
    private func releaseKeyboard() {
        focusedField = nil
        dismissKeyboard()
    }

    private func tmuxExecutableInputRow() -> some View {
        textInputRow(
            title: "tmux Executable Path",
            placeholder: "Automatic",
            keyPath: \.tmuxExecutablePath,
            field: .tmuxExecutablePath,
            validationMessage: tmuxExecutablePathMessage,
            keyboardType: .URL,
            submitLabel: .go,
            note: executablePathNote(for: .tmux, path: draft.tmuxExecutablePath),
            accessibilityIdentifier: "connection.tmux-executable"
        )
    }

    private func sessionNameInputRow(title: String) -> some View {
        textInputRow(
            title: title,
            placeholder: "e.g. main, work",
            keyPath: \.sessionName,
            field: .sessionName,
            validationMessage: sessionNameMessage,
            submitLabel: .go,
            note: sessionNameNote,
            accessibilityIdentifier: "connection.session"
        )
    }

    /// tmux keeps a name with '.' or ':' with '_' in their place, and that's the name VoiceMux saves.
    private var sessionNameNote: FieldNote? {
        let name = draft.sessionName.trimmingCharacters(in: .whitespacesAndNewlines)
        let kept = TmuxSessionName.kept(name)
        return kept == name ? nil : FieldNote(text: "tmux will name it \(kept).")
    }

    private func passwordInputRow(validationMessage: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Password")
                .font(VoiceMuxFont.font(.footnote, weight: .semibold))
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)

            SecureField(
                isClosing ? "" : "Required", text: secureBinding(for: \.password),
                prompt: VoiceMuxAppPalette.placeholderText(isClosing ? "" : "Required")
            )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .multilineTextAlignment(.leading)
                .focused($focusedField, equals: .password)
                .submitLabel(nextField(after: .password) == nil ? .go : .next)
                .onSubmit { advance(from: .password) }
                .frame(minHeight: 28)
                .accessibilityLabel("Password")
                .accessibilityIdentifier("connection.password")

            fieldValidationMessage(validationMessage)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture {
            focusedField = .password
        }
    }

    private func tailscaleAuthenticationRow() -> some View {
        Text(
            "Signs in with your Tailscale identity, so you don’t need a password or key. " +
            "If Tailscale asks you to verify, VoiceMux offers to open the verification page."
        )
        .font(VoiceMuxFont.footnote)
        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
        .padding(.vertical, 6)
        .accessibilityIdentifier("connection.authentication.tailscale-info")
    }

    @ViewBuilder
    private func privateKeyInputRows() -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let inspection = privateKeyInspection {
                privateKeySelectedRows(inspection)
            } else {
                privateKeyEmptyRows()
            }

            fieldValidationMessage(privateKeyImportError ?? validation.privateKey)
        }
        .padding(.vertical, 6)

        if shouldShowPrivateKeyPassphrase {
            privateKeyPassphraseRow()
        }
    }

    private func binding(for keyPath: WritableKeyPath<TmuxConnectionDraft, String>) -> Binding<String> {
        Binding(
            get: { draft[keyPath: keyPath] },
            set: { newValue in
                // A host never has a space, nor a port a letter: they don't go in.
                let kept = switch keyPath {
                case \.host: TmuxConnectionDraft.hostInput(newValue)
                case \.port: TmuxConnectionDraft.portInput(newValue)
                default: newValue
                }
                onChange { draft in
                    draft[keyPath: keyPath] = newValue
                }
                // A field shows what was typed until its text changes: what was typed goes in first, then a frame
                // later what is kept, so the field drops the space or the letter as well.
                if kept != newValue {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(50))
                        onChange { draft in
                            draft[keyPath: keyPath] = kept
                        }
                    }
                }
            }
        )
    }

    private func secureBinding(
        for keyPath: WritableKeyPath<TmuxConnectionDraft, String>
    ) -> Binding<String> {
        isClosing ? .constant("") : binding(for: keyPath)
    }

    /// Segmented at regular sizes; at accessibility sizes, where "Password", "Private Key" and "Tailscale SSH"
    /// clip to "Passw…", a menu.
    @ViewBuilder
    private var authenticationMethodPicker: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VoiceMuxMenuPicker(
                title: "Method",
                selection: authenticationKindBinding,
                valueTitle: Self.authenticationMethodTitle(draft.authenticationKind)
            ) {
                authenticationMethodOptions
            }
            .tint(.secondary)
            .accessibilityIdentifier("connection.authentication.method")
        } else {
            Picker("Method", selection: authenticationKindBinding) {
                authenticationMethodOptions
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("connection.authentication.method")
        }
    }

    private var authenticationMethodOptions: some View {
        ForEach([SSHAuthenticationKind.password, .privateKey, .none], id: \.self) { kind in
            Text(Self.authenticationMethodTitle(kind)).tag(kind)
        }
    }

    private static func authenticationMethodTitle(_ kind: SSHAuthenticationKind) -> String {
        switch kind {
        case .password: "Password"
        case .privateKey: "Private Key"
        case .none: "Tailscale SSH"
        }
    }

    private var usesTmuxConfigBinding: Binding<Bool> {
        Binding(
            get: { draft.usesTmuxConfig },
            set: { newValue in
                releaseKeyboard()
                onChange { draft in
                    draft.usesTmuxConfig = newValue
                }
            }
        )
    }

    private var authenticationKindBinding: Binding<SSHAuthenticationKind> {
        Binding(
            get: { draft.authenticationKind },
            set: { newValue in
                privateKeyImportError = nil
                publicKeyCopyMessage = nil
                // A control, not a field: the keyboard goes, so what the method shows below isn't under it.
                releaseKeyboard()
                onChange { draft in
                    draft.authenticationKind = newValue
                }
            }
        )
    }

    private var importedPrivateKeyTitle: String {
        if draft.secureEnclaveKey != nil {
            return "Secure Enclave key"
        }
        if !draft.privateKeyFileName.isEmpty {
            return draft.privateKeyFileName
        }
        return privateKeyInspection?.keyType.displayName ?? "Private key"
    }

    private var importedPrivateKeySubtitle: String {
        if let inspection = privateKeyInspection {
            return "\(inspection.keyType.displayName) \(inspection.publicFingerprint)"
        }
        return "Private key"
    }

    private var privateKeyInspection: SSHPrivateKeyInspection? {
        try? draft.privateKeyCredential.inspect()
    }

    private var shouldShowPrivateKeyPassphrase: Bool {
        guard draft.authenticationKind == .privateKey else {
            return false
        }
        return privateKeyInspection?.isEncrypted == true || !draft.privateKeyPassphrase.isEmpty
    }

    private func privateKeyEmptyRows() -> some View {
        VStack(alignment: .leading, spacing: 0) {
            privateKeyActionButton(
                title: "Import Private Key",
                systemImage: "square.and.arrow.down",
                accessibilityIdentifier: "connection.private-key.import"
            ) {
                presentPrivateKeyImporter()
            }

            privateKeyActionDivider()

            privateKeyActionButton(
                title: "Paste Private Key",
                systemImage: "doc.on.clipboard",
                accessibilityIdentifier: "connection.private-key.paste"
            ) {
                pastePrivateKeyFromClipboard()
            }

            privateKeyActionDivider()

            if SecureEnclaveSSHKey.isSupported {
                privateKeyActionButton(
                    title: "Generate Secure Enclave Key",
                    systemImage: "lock.shield",
                    accessibilityIdentifier: "connection.private-key.generate-secure-enclave",
                    showsDeviceKeyInfo: true
                ) {
                    generateSecureEnclaveKey()
                }

                privateKeyActionDivider()
            }

            privateKeyActionButton(
                title: "Generate ED25519 Key",
                systemImage: "key.horizontal",
                accessibilityIdentifier: "connection.private-key.generate"
            ) {
                generatePrivateKey()
            }
        }
    }

    private func privateKeySelectedRows(_ inspection: SSHPrivateKeyInspection) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            privateKeySelectedSummary()

            privateKeySectionDivider()

            privateKeyCopyPublicKeyButton(inspection)

            privateKeySectionDivider()

            privateKeyInstallButton()

            privateKeySectionDivider()

            privateKeyChangeMenu()
        }
    }

    private func privateKeySelectedSummary() -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(importedPrivateKeyTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(importedPrivateKeySubtitle)
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .lineLimit(1)
            }

            Spacer(minLength: 12)

            if draft.secureEnclaveKey != nil {
                DeviceKeyInfoButton()
            }
        }
    }

    private func privateKeyCopyPublicKeyButton(_ inspection: SSHPrivateKeyInspection) -> some View {
        Button {
            copyPublicKey(inspection.publicKeyLine)
        } label: {
            privateKeyOutcomeLabel(
                title: "Copy Public Key",
                subtitle: "Add to ~/.ssh/authorized_keys on the server",
                systemImage: "doc.on.doc",
                outcome: publicKeyCopyMessage.map { message in
                    PrivateKeyActionOutcome(
                        message: message,
                        systemImage: "checkmark",
                        style: AnyShapeStyle(.secondary),
                        accessibilityIdentifier: "connection.private-key.copy-status"
                    )
                }
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("connection.private-key.copy-public")
    }

    private func privateKeyInstallButton() -> some View {
        let target: SSHPublicKeyInstallTarget?
        do {
            target = try publicKeyInstallTarget(draft)
        } catch {
            target = nil
        }
        let outcome: PrivateKeyActionOutcome? = if let confirmation = publicKeyInstallConfirmation,
                                                   let target,
                                                   confirmation.matches(target) {
            PrivateKeyActionOutcome(
                message: confirmation.success.message,
                systemImage: "checkmark.circle.fill",
                style: AnyShapeStyle(.green),
                accessibilityIdentifier: "connection.private-key.install-status"
            )
        } else {
            nil
        }

        return Button {
            dismissKeyboard()
            guard let target, let setupSessionID else { return }
            publicKeyInstallRequest = SSHPublicKeyInstallRequest(
                draft: draft,
                target: target,
                setupSessionID: setupSessionID
            )
        } label: {
            privateKeyOutcomeLabel(
                title: "Install on Server",
                subtitle: "Add this public key using a one-time password",
                systemImage: "square.and.arrow.down.on.square",
                outcome: outcome
            )
        }
        .buttonStyle(.plain)
        .disabled(isActionInProgress || target == nil || setupSessionID == nil)
        .accessibilityIdentifier("connection.private-key.install")
    }

    /// Once the row's action has run, its outcome takes the place of the
    /// icon and the explanatory subtitle.
    private func privateKeyOutcomeLabel(
        title: String,
        subtitle: String,
        systemImage: String,
        outcome: PrivateKeyActionOutcome?
    ) -> some View {
        let style = outcome?.style ?? AnyShapeStyle(.secondary)
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: outcome?.systemImage ?? systemImage)
                .font(VoiceMuxFont.font(.body, weight: .semibold))
                .foregroundStyle(style)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .foregroundStyle(.primary)

                Group {
                    if let outcome {
                        Text(outcome.message)
                            .accessibilityIdentifier(outcome.accessibilityIdentifier)
                    } else {
                        Text(subtitle)
                    }
                }
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(style)
            }

            Spacer(minLength: 12)
        }
        .contentShape(Rectangle())
    }

    private func acceptPublicKeyInstallCompletion(
        _ completion: SSHPublicKeyInstallCompletion
    ) {
        let activeTarget: SSHPublicKeyInstallTarget
        do {
            activeTarget = try publicKeyInstallTarget(draft)
        } catch {
            return
        }
        guard completion.matchesActiveSetup(
            target: activeTarget,
            setupSessionID: setupSessionID
        ) else {
            return
        }
        publicKeyInstallConfirmation = SSHPublicKeyInstallConfirmation(
            success: completion.success,
            target: completion.target
        )
    }

    private func privateKeyChangeMenu() -> some View {
        Menu {
            Button {
                presentPrivateKeyImporter()
            } label: {
                Label("Import Different Key", systemImage: "square.and.arrow.down")
            }

            Button {
                pastePrivateKeyFromClipboard()
            } label: {
                Label("Paste Different Key", systemImage: "doc.on.clipboard")
            }

            Button {
                generatePrivateKey()
            } label: {
                Label("Generate New ED25519 Key", systemImage: "key.horizontal")
            }

            if SecureEnclaveSSHKey.isSupported {
                Button {
                    generateSecureEnclaveKey()
                } label: {
                    Label("Generate Secure Enclave Key", systemImage: "lock.shield")
                }
            }

            Button(role: .destructive) {
                removePrivateKey()
            } label: {
                Label("Remove Private Key", systemImage: "trash")
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "ellipsis.circle")
                    .font(VoiceMuxFont.font(.body, weight: .semibold))
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Change Key")
                        .foregroundStyle(.primary)

                    Text("Import, paste, generate, remove")
                        .font(VoiceMuxFont.footnote)
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                }

                Spacer(minLength: 12)

                Image(systemName: "chevron.up.chevron.down")
                    .font(VoiceMuxFont.font(.footnote, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("connection.private-key.change")
    }

    private func privateKeyPassphraseRow() -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Key Passphrase")
                .font(VoiceMuxFont.font(.footnote, weight: .semibold))
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)

            SecureField(
                isClosing ? "" : "Required for encrypted keys",
                text: secureBinding(for: \.privateKeyPassphrase),
                prompt: VoiceMuxAppPalette.placeholderText(isClosing ? "" : "Required for encrypted keys")
            )
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .multilineTextAlignment(.leading)
            .focused($focusedField, equals: .privateKeyPassphrase)
            .submitLabel(nextField(after: .privateKeyPassphrase) == nil ? .go : .next)
            .onSubmit { advance(from: .privateKeyPassphrase) }
            .frame(minHeight: 28)
            .accessibilityLabel("Key Passphrase")
            .accessibilityIdentifier("connection.private-key.passphrase")

            fieldValidationMessage(validation.privateKeyPassphrase)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture {
            focusedField = .privateKeyPassphrase
        }
    }

    /// `showsDeviceKeyInfo` adds the info button about keys made on this device, apart from the row's own tap.
    private func privateKeyActionButton(
        title: String,
        systemImage: String,
        accessibilityIdentifier: String,
        isDestructive: Bool = false,
        showsDeviceKeyInfo: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 12) {
                    Image(systemName: systemImage)
                        .font(VoiceMuxFont.font(.body, weight: .semibold))
                        .foregroundStyle(isDestructive ? Color.red : Color.secondary)
                        .frame(width: 22)

                    Text(title)
                        .foregroundStyle(isDestructive ? Color.red : Color.primary)
                        .lineLimit(1)

                    Spacer(minLength: 12)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(accessibilityIdentifier)

            if showsDeviceKeyInfo {
                DeviceKeyInfoButton()
            }
        }
    }

    private func privateKeyActionDivider() -> some View {
        Rectangle()
            .fill(LibraryHomePalette.separator)
            .frame(height: 1)
            .padding(.leading, 34)
    }

    private func privateKeySectionDivider() -> some View {
        Rectangle()
            .fill(LibraryHomePalette.separator)
            .frame(height: 1)
    }

    private func presentPrivateKeyImporter() {
        privateKeyImportError = nil
        dismissKeyboard()
        isPrivateKeyImporterPresented = true
    }

    private func handlePrivateKeyImport(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { return }
            let hasScopedAccess = url.startAccessingSecurityScopedResource()
            defer {
                if hasScopedAccess {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard data.count <= SSHPrivateKeyInspector.maxByteCount else {
                throw SSHPrivateKeyInspectionError.tooLarge
            }
            guard let pem = String(data: data, encoding: .utf8) else {
                throw SSHPrivateKeyInspectionError.invalidOpenSSHPrivateKey
            }

            let inspection = try SSHPrivateKeyInspector.inspect(pem)
            privateKeyImportError = nil
            publicKeyCopyMessage = nil
            onChange { draft in
                draft.authenticationKind = .privateKey
                draft.secureEnclaveKey = nil
                draft.privateKeyPEM = inspection.normalizedPEM
                draft.privateKeyFileName = url.lastPathComponent
                draft.privateKeyPassphrase = ""
            }
        } catch {
            if let error = error as? SSHPrivateKeyInspectionError {
                privateKeyImportError = error.localizedDescription
            } else {
                privateKeyImportError = "Private key could not be imported."
            }
        }
    }

    private func removePrivateKey() {
        privateKeyImportError = nil
        publicKeyCopyMessage = nil
        Haptic.tap()
        onChange { draft in
            draft.secureEnclaveKey = nil
            draft.privateKeyPEM = ""
            draft.privateKeyFileName = ""
            draft.privateKeyPassphrase = ""
        }
    }

    private func pastePrivateKeyFromClipboard() {
        guard let pem = UIPasteboard.general.string else {
            privateKeyImportError = "Clipboard does not contain a private key."
            Haptic.error()
            return
        }

        do {
            let inspection = try SSHPrivateKeyInspector.inspect(pem)
            privateKeyImportError = nil
            publicKeyCopyMessage = nil
            Haptic.tap()
            onChange { draft in
                draft.authenticationKind = .privateKey
                draft.secureEnclaveKey = nil
                draft.privateKeyPEM = inspection.normalizedPEM
                draft.privateKeyFileName = "Pasted private key"
                draft.privateKeyPassphrase = ""
            }
        } catch {
            if let error = error as? SSHPrivateKeyInspectionError {
                privateKeyImportError = error.localizedDescription
            } else {
                privateKeyImportError = "Clipboard private key could not be read."
            }
            Haptic.error()
        }
    }

    private func generateSecureEnclaveKey() {
        do {
            let key = try SecureEnclaveSSHKey.generate()
            privateKeyImportError = nil
            publicKeyCopyMessage = nil
            onChange { draft in
                draft.authenticationKind = .privateKey
                draft.privateKeyPEM = ""
                draft.privateKeyPassphrase = ""
                draft.privateKeyFileName = ""
                draft.secureEnclaveKey = key
            }
            Haptic.tap()
        } catch {
            privateKeyImportError = error.localizedDescription
            Haptic.error()
        }
    }

    private func generatePrivateKey() {
        let generated = SSHPrivateKeyInspector.generateEd25519()
        privateKeyImportError = nil
        publicKeyCopyMessage = nil
        Haptic.tap()
        onChange { draft in
            draft.authenticationKind = .privateKey
            draft.secureEnclaveKey = nil
            draft.privateKeyPEM = generated.privateKeyPEM
            draft.privateKeyFileName = "Generated ED25519 key"
            draft.privateKeyPassphrase = ""
        }
    }

    private func copyPublicKey(_ publicKeyLine: String) {
        UIPasteboard.general.string = publicKeyLine
        publicKeyCopyMessage = "Copied"
        releaseKeyboard()
        Haptic.tap()
    }

    @ViewBuilder
    private func fieldValidationMessage(_ message: String?) -> some View {
        if let message {
            Text(message)
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(.red)
        }
    }
}

private extension ConnectionSetupView {
    var primaryActionTitle: String {
        switch mode {
        case .newServer:
            "Add"
        case .newWorkspace:
            "Start"
        case .editServer(_, let reconnectWorkspaceID, let unsavedReconnect):
            reconnectWorkspaceID == nil && unsavedReconnect == nil ? "Save" : "Connect"
        case .editWorkspace:
            "Save"
        }
    }
}

private struct ConnectionServerSummaryRow: View {
    let draft: TmuxConnectionDraft

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "server.rack")
                .font(VoiceMuxFont.font(.callout, weight: .semibold))
                .foregroundStyle(LibraryHomePalette.rowIconForeground)
                .frame(width: 30, height: 30)
                .background(LibraryHomePalette.rowIconSurface, in: RoundedRectangle(cornerRadius: 7))

            VStack(alignment: .leading, spacing: 4) {
                Text(draft.displayName)
                    .font(VoiceMuxFont.headline)
                    .lineLimit(1)

                Text("\(draft.username)@\(draft.host)\(draft.resolvedPort.map { $0 == TmuxConnectionDraft.defaultPort ? "" : ":\($0)" } ?? ":\(draft.port)")")
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

@MainActor
private func dismissKeyboard() {
    UIApplication.shared.sendAction(
        #selector(UIResponder.resignFirstResponder),
        to: nil,
        from: nil,
        for: nil
    )
}

private extension View {
    /// Runs `action` when someone pulls down this sheet while `interactiveDismissDisabled` holds it, so the sheet can
    /// ask what to do, as iOS's own forms do. SwiftUI only reports dismissals that happen.
    func onSheetDismissAttempt(_ action: @escaping () -> Void) -> some View {
        background(SheetDismissAttemptObserver(action: action))
    }
}

/// UIKit tells a sheet's presentation controller delegate about a refused pull. SwiftUI owns that delegate, so the
/// observer puts a proxy in front of it that reports the attempt and passes every other call on, which keeps SwiftUI's
/// own handling, such as running the sheet's `onDismiss`.
private struct SheetDismissAttemptObserver: UIViewControllerRepresentable {
    let action: () -> Void

    func makeUIViewController(context: Context) -> Observer {
        Observer(action: action)
    }

    func updateUIViewController(_ observer: Observer, context: Context) {
        observer.action = action
    }

    final class Observer: UIViewController {
        var action: () -> Void
        /// The presentation controller holds its delegate weakly.
        private var proxy: DismissAttemptProxy?

        init(action: @escaping () -> Void) {
            self.action = action
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            // The sheet's presentation controller belongs to the outermost controller of its content.
            var root: UIViewController = self
            while let parent = root.parent {
                root = parent
            }
            guard let presentation = root.presentationController,
                  !(presentation.delegate is DismissAttemptProxy)
            else { return }
            let proxy = DismissAttemptProxy(forwardingTo: presentation.delegate) { [weak self] in
                self?.action()
            }
            presentation.delegate = proxy
            self.proxy = proxy
        }
    }

    final class DismissAttemptProxy: NSObject, UIAdaptivePresentationControllerDelegate {
        /// Set once, in init. The Objective-C overrides below read it outside the main actor's view, and a weak
        /// reference is safe to read from any thread.
        nonisolated(unsafe) private weak var forwardee: (any UIAdaptivePresentationControllerDelegate)?
        private let onAttempt: () -> Void

        init(forwardingTo forwardee: (any UIAdaptivePresentationControllerDelegate)?, onAttempt: @escaping () -> Void) {
            self.forwardee = forwardee
            self.onAttempt = onAttempt
        }

        func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) {
            onAttempt()
            forwardee?.presentationControllerDidAttemptToDismiss?(presentationController)
        }

        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || forwardee?.responds(to: selector) == true
        }

        override func forwardingTarget(for selector: Selector!) -> Any? {
            forwardee?.responds(to: selector) == true ? forwardee : super.forwardingTarget(for: selector)
        }
    }
}

private struct FailureView: View {
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            Text("VoiceMux failed")
                .font(VoiceMuxFont.headline)
            Text(message)
                .font(VoiceMuxFont.footnote)
                .multilineTextAlignment(.center)
        }
        .padding()
    }
}

private extension View {
    /// The form's key action: on iOS 26 the bar's plain glass in its own ink, as every bar button there is (the user's
    /// call of 2026-12-08, no accent fill); before it, the accent in semibold.
    @ViewBuilder
    func formConfirmationStyle() -> some View {
        if #available(iOS 26.0, *) {
            self
        } else {
            fontWeight(.semibold)
                .tint(VoiceMuxAccent.fill)
        }
    }

    /// Before iOS 26, the subtitle goes in a two-line title view.
    @ViewBuilder
    func navigationTitle(_ title: String, withSubtitle subtitle: String) -> some View {
        if #available(iOS 26.0, *) {
            navigationTitle(title)
                .navigationSubtitle(subtitle)
        } else {
            navigationTitle(title)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 0) {
                            Text(title)
                                .font(VoiceMuxFont.headline)
                            Text(subtitle)
                                .font(VoiceMuxFont.caption)
                                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
        }
    }
}

private extension View {
    /// Puts a setting's source line under it, in the same Form row.
    func settingSourceLine<Line: View>(_ line: Line) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            self
            line
        }
    }
}
