import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A presentation of the shell's own that waits for the agent drawer to dock and go.
enum DrawerHeldPresentation: Hashable {
    case tailscaleSSHCheck
    case settingsSaveFailure
}

/// The setup the connection setup sheet keeps showing while it closes, after
/// the model has let go of it. A reference, so keeping it current on every
/// draft change doesn't redraw the shell.
final class LastConnectionSetup {
    var setup: VoiceMuxRootModel.ConnectionSetupState?
}

/// The setup sheet's discard question as SwiftUI last reported it, and whether an X waits for it to close. A
/// reference, so keeping it current doesn't redraw the shell.
final class SetupDiscardQuestion {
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
            model.onScreenTerminalSettings.font?.postScriptName ?? "default"
        ]
    }
    var model: VoiceMuxRootModel
    let composer: GhosttyComposerModel
    let shortcutStore: ShortcutStore
    @Binding var tailscaleSSHCheckRequest: TailscaleSSHCheckRequest?
    @State private var retainedTerminalID: SavedWorkspace.ID?
    @State var isSessionSwitcherPresented = false
    /// Settings over the terminal, from the navigation menu's Servers level.
    @State var isTerminalSettingsPresented = false
    /// Settings opens at the agent's section: the drawer's set-up hint opened it.
    @State var terminalSettingsOpensAtAgent = false
    /// The shell's presentations waiting for the agent drawer to dock and go, and the docking they wait on, which
    /// docks the drawer before the terminal or the shell presents anything of its own. Observed, so the shell's
    /// own presentations wait for the drawer's sheet to go.
    @StateObject private var drawerHolds = AgentDrawerHeldPresentations<DrawerHeldPresentation>(
        docking: AgentDrawerDocking()
    )
    var agentDrawerDocking: AgentDrawerDocking { drawerHolds.docking }
    /// Where the selected terminal screen shows the agent's sheet where it is.
    @State var locationBridge = TerminalLocationBridge()
    @State var presentedServerID: SavedServer.ID?
    @State var connectionSetupSheetShowsServerSummary = true
    @State var isConnectionSetupSheetPresented = false
    @State var isConfirmingSetupDiscard = false
    @State var setupDiscardQuestion = SetupDiscardQuestion()
    @State var lastConnectionSetup = LastConnectionSetup()
    /// The first-run wizard, on a first launch.
    @State var setupRun: SetupRun?
    /// Per process, not per shell: a library that fails and loads again rebuilds the shell.
    @MainActor static var hasCheckedFirstRun = false

    var body: some View {
        ZStack {
            activeTerminalLayer
            routeLayer
        }
        // Here, not on the route layer, which is empty under a terminal: a launch that opens one logs it too.
        .logsScreen(screenName)
        // Inside the app theme, which the wizard takes.
        .setupWizard($setupRun, context: setupContext, onOpenServer: { presentedServerID = $0 })
        .task { presentFirstRunIfNeeded() }
        .agentSettingsEnvironment(agentSettingsActions, developer: agentDeveloperActions)
        // Failures that might work on another try, at the top, over the terminal, Home and any sheet.
        .background(VoiceMuxToastWindowInstaller(queue: .shared, theme: shownTerminalTheme))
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
                terminalFontSize: GhosttyTerminalAppearancePolicy.currentDeviceFontSize(
                    settings: model.onScreenTerminalSettings
                )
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
        .sheet(
            isPresented: $isTerminalSettingsPresented,
            onDismiss: { terminalSettingsOpensAtAgent = false },
            content: {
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
        )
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
            },
            content: {
                connectionSetupSheet
                    .voicemuxAppTheme(shownTerminalTheme)
                    .tailscaleSSHCheckAlert(
                        request: $tailscaleSSHCheckRequest,
                        isActive: true
                    )
            }
        )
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
            // A closing sheet holding a password first redraws its secure fields empty, or iOS offers to save the
            // password, and goes once that is drawn (dismissClosedSetupSheet). A turn isn't enough: after Save the
            // main thread can be busy for longer. A sheet without one has nothing to redraw and goes at once.
            guard lastConnectionSetup.setup.map({ holdsSecretText($0.draft) }) ?? false else {
                isConnectionSetupSheetPresented = false
                return
            }
            // Should the redraw never come, the sheet still goes. Not sooner: a busy redraw has taken 0.8 s.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                isConnectionSetupSheetPresented = showsConnectionSetupSheet
            }
        }
        // An agent's tool can change the settings while the drawer is up.
        .onChange(of: model.terminalSettingsSaveFailed, initial: true) { _, failed in
            if failed { drawerHolds.hold(.settingsSaveFailure) } else { drawerHolds.withdraw(.settingsSaveFailure) }
        }
        // Once the drawer is out of the way: a toast under its sheet would go unseen.
        .onChange(of: settingsSaveFailureIsShowable) { _, showable in
            guard showable else { return }
            model.dismissTerminalSettingsSaveFailure()
            VoiceMuxToastQueue.shared.post(
                .error, "Settings weren’t saved", action: .init(title: ErrorCopy.tryAgain) {
                    Task { await model.retryTerminalSettingsSave() }
                }
            )
        }
    }

    /// Whether `presentation` may show: not held for the agent drawer, and the drawer's sheet not on screen.
    func isClearOfDrawer(_ presentation: DrawerHeldPresentation) -> Bool {
        drawerHolds.isClear(presentation)
    }

    var selectedTerminalID: SavedWorkspace.ID? {
        guard case .terminal(let id) = model.state else {
            return nil
        }

        return id
    }

    /// The terminal on screen sets the window's theme. Terminals stay alive
    /// behind Home, which wears the library's theme: this device's, else the built-in one.
    var shownTerminalTheme: TerminalTheme {
        guard let selectedTerminalID,
              let entry = model.activeTerminalScreenEntries.first(where: { $0.id == selectedTerminalID })
        else { return model.onScreenTerminalSettings.theme }
        return entry.presentation.terminalTheme
    }

    var visibleTerminalID: SavedWorkspace.ID? {
        selectedTerminalID ?? retainedTerminalID ?? model.activeTerminalScreenEntries.first?.id
    }

    var selectedActiveSession: ActiveTerminalSession? {
        guard let selectedTerminalID else { return nil }
        return model.activeSessions.first { $0.id == selectedTerminalID }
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
