import Observation
import SwiftUI

/// Why setup couldn't check or install the plugin, as the page says it.
enum TmuxPluginFailure: Equatable, Sendable {
    case unreachable, authentication, hostKey, configChanged, fetchFailed, restoreFailed, other

    init(_ error: any Error) {
        switch error {
        case TmuxPluginRemoteError.configChanged: self = .configChanged
        case TmuxPluginRemoteError.cloneFailed, TmuxPluginRemoteError.installFailed: self = .fetchFailed
        case TmuxPluginRemoteError.restoreFailed: self = .restoreFailed
        case is TmuxPluginRemoteError: self = .other
        case TrustedHostStoreError.hostKeyTrustRequired: self = .hostKey
        default:
            switch ServerCheckFailure(error) {
            case .unreachable, .offline: self = .unreachable
            case .authentication: self = .authentication
            case .other: self = .other
            }
        }
    }
}

/// Setup's step 5, and the focused tmux wizard: checks a saved server for TPM and the VoiceMux tmux plugin, shows
/// the exact change to its tmux config, and after the user confirms, backs the config up, writes the change and
/// installs the plugin. A successful install turns on the server's tmux config.
@Observable @MainActor final class TmuxPluginSetupStep: SetupStep, SetupStepBusy, SetupStepEnding {
    enum Phase: Equatable {
        case noServer
        case checking
        case checkFailed(TmuxPluginFailure)
        case ready(TmuxPluginSetupPlan)
        case installing
        case installed(TmuxPluginInstallResult)
        case installFailed(TmuxPluginFailure)
    }

    /// Servers this app session found or made the plugin on, so a step made later still shows `installed` before
    /// tmux's options reach the model.
    private static var installedServerIDs: Set<SavedServer.ID> = []

    let id = SetupStepID.tmuxPlugin
    let title = "tmux plugin"
    let settingsRowTitle = "Install the plugin…"
    let canSkip = true

    @ObservationIgnored private let model: VoiceMuxRootModel
    /// What this run's earlier steps did: the server step 1 connected.
    private let run: SetupRunShared
    /// The user chose the server, so the default no longer moves it.
    @ObservationIgnored private var userPicked = false
    @ObservationIgnored private let remote: any TmuxPluginRemote
    @ObservationIgnored private var work: Task<Void, Never>?

    private(set) var phase: Phase
    /// What the last check found, for the status box.
    private(set) var probe: TmuxPluginProbe?
    /// The change the page shows and install makes, kept for a retry after a failed install.
    private(set) var change: TmuxPluginChange?
    /// The server checked and installed on; `selectServer` changes it.
    private(set) var serverID: SavedServer.ID?
    /// The confirmation before anything is written.
    var isConfirming = false
    private(set) var turnedOnTmuxConfig = false
    private var installedHere = false

    init(context: SetupContext, remote: (any TmuxPluginRemote)? = nil) {
        model = context.model
        run = context.run
        if let remote {
            self.remote = remote
        } else {
            self.remote = Self.fake(environment: context.environment) ?? LiveTmuxPluginRemote(model: context.model)
        }
        let serverID = Self.defaultServerID(
            connected: context.run.connectedServerID,
            onScreen: context.model.settingsServerID,
            lastShown: context.model.lastShownServerID,
            servers: context.model.library.servers.map(\.id)
        )
        self.serverID = serverID
        phase = serverID == nil ? .noServer : .checking
    }

    private static func fake(environment: [String: String]) -> (any TmuxPluginRemote)? {
        #if DEBUG || VOICEMUX_LIVE_UI_TESTING
        FakeTmuxPluginRemote(environment: environment)
        #else
        nil
        #endif
    }

    /// The server step 1 connected in this run, else the one on screen, else the one last shown, else the last.
    static func defaultServerID(
        connected: SavedServer.ID?, onScreen: SavedServer.ID?, lastShown: SavedServer.ID?, servers: [SavedServer.ID]
    ) -> SavedServer.ID? {
        [connected, onScreen, lastShown].compactMap { $0 }.first(where: servers.contains) ?? servers.last
    }

    /// The default server now, which step 1 may have changed since the step was made.
    private var currentDefaultServerID: SavedServer.ID? {
        Self.defaultServerID(
            connected: run.connectedServerID,
            onScreen: model.settingsServerID,
            lastShown: model.lastShownServerID,
            servers: model.library.servers.map(\.id)
        )
    }

    /// The server step 1 connected, which the page follows.
    var runConnectedServerID: SavedServer.ID? { run.connectedServerID }

    var settingsBadge: String? {
        let installed = installedHere || model.library.servers.contains {
            model.tmuxConfigs[$0.id]?.schema != nil || Self.installedServerIDs.contains($0.id)
        }
        return installed ? "installed" : nil
    }

    var servers: [SavedServer] { model.library.servers }

    var serverName: String {
        serverID.flatMap { model.library.server(id: $0)?.displayName } ?? "the server"
    }

    func doneSummary() -> String { title }

    // MARK: Work

    /// The wizard waits while the install runs: the script may be writing the config.
    var isBusy: Bool { phase == .installing }

    /// The run moved on: a check in flight no longer matters. An install holds the run, so none is running.
    func stepConcluded(_ outcome: SetupOutcome) {
        work?.cancel()
    }

    func wizardClosed() {
        work?.cancel()
    }

    /// The server can change except while an install runs on it: switching would cut its connection while the
    /// script may still write the config.
    var canChangeServer: Bool { phase != .installing }

    /// Checks `id` instead, unless an install is running.
    func selectServer(_ id: SavedServer.ID) {
        guard canChangeServer, id != serverID else { return }
        userPicked = true
        serverID = id
        startCheck()
    }

    /// When the page shows: moves to the default server if it changed (step 1 connected one after this step was
    /// made, with the rest of the run's steps) and the user hasn't picked one, then checks it if it isn't checked.
    func checkIfNeeded() {
        if !userPicked, canChangeServer, currentDefaultServerID != serverID {
            serverID = currentDefaultServerID
            if serverID == nil {
                work?.cancel()
                work = nil
                phase = .noServer
            } else {
                startCheck()
            }
            return
        }
        if phase == .checking, work == nil { startCheck() }
    }

    func startCheck() {
        work?.cancel()
        work = Task { await check() }
    }

    /// Waits for a check or install a button started.
    func waitForWork() async {
        await work?.value
    }

    func check() async {
        guard let serverID else {
            phase = .noServer
            return
        }
        phase = .checking
        // Nothing the last check found applies to this one.
        probe = nil
        change = nil
        do {
            let probe = try await remote.detect(serverID: serverID)
            guard serverID == self.serverID, !Task.isCancelled else { return }
            self.probe = probe
            let plan = TmuxPluginSetupPlan.make(from: probe)
            if case .install(let change) = plan { self.change = change }
            if plan == .installed { markInstalled(serverID) }
            phase = .ready(plan)
        } catch {
            guard serverID == self.serverID, !Task.isCancelled, !(error is CancellationError) else { return }
            phase = .checkFailed(TmuxPluginFailure(error))
        }
    }

    func confirmInstall() {
        isConfirming = true
    }

    /// The confirmation's Back Up and Install.
    func startInstall() {
        work?.cancel()
        work = Task { await install() }
    }

    func install() async {
        guard let serverID, let change else { return }
        phase = .installing
        do {
            let result = try await remote.install(change, serverID: serverID)
            if model.library.server(id: serverID)?.usesTmuxConfig == false {
                do {
                    try await model.setUsesTmuxConfig(true, forServer: serverID)
                    turnedOnTmuxConfig = true
                } catch {
                    VoiceMuxLog.error(.settings, "setup.tmuxPlugin.tmuxConfigFailed", error: error)
                }
            }
            markInstalled(serverID)
            phase = .installed(result)
        } catch {
            guard serverID == self.serverID, !(error is CancellationError) else { return }
            phase = .installFailed(TmuxPluginFailure(error))
        }
    }

    private func markInstalled(_ serverID: SavedServer.ID) {
        installedHere = true
        Self.installedServerIDs.insert(serverID)
    }

    // MARK: Words

    /// The lines after a successful install.
    var resultLines: [String] {
        guard case .installed(let result) = phase else { return [] }
        var lines = [
            result.isLoaded
                ? "Installed. VoiceMux now reads its settings from tmux on \(serverName)."
                : "Installed. tmux loads it the next time it starts on \(serverName).",
        ]
        if let backup = result.backupPath { lines.append("Your old config is at \(backup).") }
        if turnedOnTmuxConfig { lines.append("Turned on Use tmux config for \(serverName).") }
        return lines
    }

    /// A plain note in place of the check, or nil.
    var noteText: String? {
        phase == .noServer ? "Connect a server first. You can install the plugin later from Settings." : nil
    }

    /// What went wrong, with the fix, or nil.
    var failureText: String? {
        let config = change?.configPath ?? probe?.configPath ?? "the tmux config"
        switch phase {
        case .checkFailed(let failure), .installFailed(let failure):
            return switch failure {
            case .unreachable: "Couldn’t reach \(serverName). Check the address, port, network or VPN."
            case .authentication: "\(serverName) turned down the saved credentials. Update them in Edit Server."
            case .hostKey: "Open \(serverName) once to check its host key, then try again."
            case .configChanged:
                "\(config) changed on the server since VoiceMux read it. Check again to see the new lines."
            case .fetchFailed: "Couldn’t download the plugin to \(serverName). Your config is unchanged. Try again later."
            case .restoreFailed:
                "Couldn’t install the plugin on \(serverName), and couldn’t put \(config) back. "
                    + "Your old config is beside it, in a file whose name ends .voicemux-backup and the time."
            case .other: "Couldn’t install the plugin on \(serverName). Your config is unchanged."
            }
        case .ready(.cannot(let blocker)):
            return switch blocker {
            case .noTmux: "tmux isn’t on \(serverName)."
            case .noGit: "git isn’t on \(serverName), so VoiceMux can’t fetch the plugin. Install git or TPM, then check again."
            case .configTooLarge: "\(config) is too large to change here. Add this line yourself:"
            }
        default:
            return nil
        }
    }

    // MARK: Pages

    func pageCount(in mode: SetupMode) -> Int {
        mode == .full ? 1 : 3
    }

    func page(at index: Int, in mode: SetupMode, actions: SetupPageActions) -> SetupPage {
        let section: TmuxPluginSetupContent.Section
        let primary: SetupButton
        var secondary: SetupButton?
        switch (mode, index) {
        case (.full, _):
            section = .full
            (primary, secondary) = installButtons(actions, onInstalled: SetupButton(title: "Continue") { actions.finishStep() })
        case (.focused, 0):
            section = .check
            (primary, secondary) = checkButtons(actions)
        case (.focused, 1):
            section = .change
            (primary, secondary) = installButtons(actions, onInstalled: SetupButton(title: "Next") { actions.next() })
        default:
            section = .result
            primary = SetupButton(title: "Done") { actions.finishStep() }
        }
        return SetupPage(
            identifier: "setup.page.tmuxPlugin.\(section.rawValue)",
            content: AnyView(TmuxPluginSetupContent(step: self, section: section)),
            primary: primary,
            secondary: secondary
        )
    }

    private func notNow(_ actions: SetupPageActions) -> SetupButton {
        SetupButton(title: "Not now") { actions.skipStep() }
    }

    /// The buttons of the page that installs: the full wizard's, and the focused wizard's second.
    private func installButtons(
        _ actions: SetupPageActions, onInstalled: SetupButton
    ) -> (SetupButton, SetupButton?) {
        switch phase {
        case .noServer:
            (SetupButton(title: "Skip for now") { actions.skipStep() }, nil)
        case .checking, .installing:
            (SetupButton(title: "Install plugin", isBusy: true) {}, nil)
        case .checkFailed:
            (SetupButton(title: "Try Again") { [weak self] in self?.startCheck() }, notNow(actions))
        case .ready(.install):
            (SetupButton(title: "Install plugin") { [weak self] in self?.confirmInstall() }, notNow(actions))
        case .ready(.installed):
            (SetupButton(title: "Continue") { actions.finishStep() }, nil)
        case .ready(.cannot):
            (SetupButton(title: "Continue") { actions.skipStep() }, nil)
        case .installed:
            (onInstalled, nil)
        case .installFailed(.configChanged):
            (SetupButton(title: "Check Again") { [weak self] in self?.startCheck() }, notNow(actions))
        case .installFailed:
            (SetupButton(title: "Try Again") { [weak self] in self?.confirmInstall() }, notNow(actions))
        }
    }

    /// The focused wizard's first page: Next once the check found something to install.
    private func checkButtons(_ actions: SetupPageActions) -> (SetupButton, SetupButton?) {
        switch phase {
        case .noServer:
            (SetupButton(title: "Skip for now") { actions.skipStep() }, nil)
        case .checking:
            (SetupButton(title: "Next", isBusy: true) {}, nil)
        case .checkFailed:
            (SetupButton(title: "Try Again") { [weak self] in self?.startCheck() }, notNow(actions))
        case .ready(.installed):
            (SetupButton(title: "Done") { actions.finishStep() }, nil)
        case .ready(.cannot):
            (SetupButton(title: "Continue") { actions.skipStep() }, nil)
        case .ready(.install), .installing, .installed, .installFailed:
            (SetupButton(title: "Next") { actions.next() }, notNow(actions))
        }
    }
}
