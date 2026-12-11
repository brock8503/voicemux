import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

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


struct VoiceMuxWorkspaceShell: View {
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
    var model: VoiceMuxRootModel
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
    /// Per process, not per shell: a library that fails and loads again rebuilds the shell.
    @MainActor private static var hasCheckedFirstRun = false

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
        model.connectionSetup != nil && !model.isConnectionSetupInWizard && !isSessionSwitcherPresented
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

    private var setupContext: SetupContext {
        SetupContext(model: model, shortcutStore: shortcutStore, environment: VoiceMuxProcessEnvironment.current)
    }

    /// Once per launch, with the library loaded: the first-run wizard for someone new, or where a cut-short first
    /// run left off. Someone with servers, or who used the app before setup existed, isn't shown it.
    private func presentFirstRunIfNeeded() {
        guard !Self.hasCheckedFirstRun else { return }
        Self.hasCheckedFirstRun = true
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
            isFirstRunStarted: progress.isFirstRunStarted, hasServers: !model.library.servers.isEmpty,
            hasPriorUse: hasPriorUse, outcomes: progress.outcomes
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

    /// The terminal on screen sets the window's theme. Terminals stay alive
    /// behind Home, which wears the library's theme: this device's, else the built-in one.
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
                onAddServer: { model.beginNewServer() },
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
