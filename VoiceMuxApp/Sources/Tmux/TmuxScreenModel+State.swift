import Foundation

extension TmuxScreenModel {
    func handleSessionState(_ state: TmuxSessionController.SessionState) {
        if state != .detached(nil) { hasLeftInitialState = true }
        if case .ready = state {
            pendingForegroundInactiveReason = nil
            startConfigMonitor()
            startKeyTableReader()
        } else {
            stopConfigMonitor()
            stopKeyTableReader()
        }
        paneAppMonitor.isAttached = state == .ready
        shellHistoryMonitor.isAttached = state == .ready
        agentStateMonitor.isAttached = state == .ready
        paneDeadMonitor.isAttached = state == .ready
        clientAnnouncer.isAttached = state == .ready
        debugChannel?.isAttached = state == .ready
        if case .detached = state,
           let reason = pendingForegroundInactiveReason {
            pendingForegroundInactiveReason = nil
            report(.disconnected(reason), source: .foreground)
            return
        }
        report(currentRuntimeState(for: state, connecting: false))
    }

    /// The app in the pane that has focus in the shown window (lowercased, as tmux reports it), nil until known.
    var focusedPaneApp: String? {
        focusedPaneID.flatMap { terminalScreenAdapter.paneApps[$0] }
    }

    /// The pane the session's active window is on.
    var focusedPaneID: TmuxPaneID? {
        guard let topology = session?.topology,
              let windowID = topology.activeWindowID
        else { return nil }
        return topology.windows.first(where: { $0.id == windowID })?.activePaneID
    }

    func announceFocusedPaneAppIfChanged() {
        let app = focusedPaneApp
        guard app != lastFocusedPaneApp else { return }
        lastFocusedPaneApp = app
        onFocusedPaneAppChange?()
        if app != nil, let pane = focusedPaneID { onShellHistoryPaneAppChange?(pane) }
    }

    /// Follows the server's config for the panes' apps: the format they are asked in, and whether any profile
    /// makes them matter. Without one, here or in this device's additions, nothing subscribes or polls.
    func applyPaneAppConfig(_ config: TmuxVoiceMuxConfig?) {
        paneAppMonitor.appFormat = config?.appFormat
        configUsesPaneProfiles = config?.usesPaneProfiles ?? false
        updateWantsApps()
        guard terminalScreenAdapter.appFormat != config?.appFormat else { return }
        terminalScreenAdapter.appFormat = config?.appFormat
        terminalScreenAdapter.refreshPaneTitles()
    }

    /// The panes' apps matter when the server's config or this device's additions name an app.
    func updateWantsApps() {
        paneAppMonitor.wantsApps = configUsesPaneProfiles || currentTerminalSettings.addsForPaneProfiles
    }

    /// Follows the server's "Use this server's tmux config" switch. Off, the server's options are neither
    /// read nor watched; on again, they are read at once.
    func setUsesTmuxConfig(_ isOn: Bool) {
        guard usesTmuxConfig != isOn else { return }
        usesTmuxConfig = isOn
        if isOn {
            if case .ready = session?.state {
                startConfigMonitor()
                startKeyTableReader()
            }
        } else {
            configMonitor?.turnOff()
            configMonitor = nil
            stopKeyTableReader()
        }
    }

    /// Settings' Try Again on a tmux config that couldn't be read. Nothing without a running monitor.
    func readTmuxConfigAgain() {
        configMonitor?.readAgain()
    }

    private func startConfigMonitor() {
        guard configMonitor == nil, usesTmuxConfig, !stopped, let controller = session?.controller else { return }
        let monitor = TmuxConfigMonitor(run: { try await controller.run($0) })
        monitor.onOptions = { [weak self] options in self?.onTmuxOptions?(options) }
        monitor.onReadResult = { [weak self] result in self?.onTmuxConfigReadResult?(result) }
        configMonitor = monitor
        if appLifecyclePhase == .background { monitor.appDidEnterBackground() }
        monitor.start()
    }

    /// One read per attach: tmux tells a control client nothing when a binding changes. The bindings are part of
    /// the server's tmux config, so a server whose config the user opted out of is never asked for them.
    private func startKeyTableReader() {
        guard keyTableReader == nil, usesTmuxConfig, !stopped, let controller = session?.controller else { return }
        let reader = TmuxKeyTableReader(run: { try await controller.run($0) })
        reader.onTable = { [weak self] table in self?.terminalScreenAdapter.tmuxKeyTable = table }
        keyTableReader = reader
        reader.start()
    }

    /// Opting out also forgets the bindings read, so the terminal holds only Ctrl+B again, for Ctrl+B [.
    private func stopKeyTableReader() {
        keyTableReader?.stop()
        keyTableReader = nil
        if !usesTmuxConfig { terminalScreenAdapter.tmuxKeyTable = nil }
    }

    func stopConfigMonitor() {
        paneAppMonitor.isAttached = false
        shellHistoryMonitor.isAttached = false
        agentStateMonitor.isAttached = false
        paneDeadMonitor.isAttached = false
        configMonitor?.stop()
        configMonitor = nil
    }

    func currentRuntimeState(
        for state: TmuxSessionController.SessionState,
        connecting: Bool
    ) -> TerminalRuntimeState {
        switch state {
        case .attaching, .syncing:
            return .connecting
        case .ready:
            return TerminalReadinessProjector.runtimeState(
                terminalScreenAdapter.terminalScreenPresentationProjection.readiness
            )
        case .detached(let reason):
            if connecting {
                // A connection is being initiated from the session's
                // initial detached state: report progress, not the stale
                // detach.
                return .connecting
            }
            if let reason {
                return .disconnected(reason.terminalDisconnectReason)
            }
            return .disconnected(
                session?.transportFailure ?? TerminalDisconnectReason(
                    kind: .unknown,
                    message: "disconnected"
                )
            )
        case .closed(let reason):
            return .disconnected(reason.terminalDisconnectReason)
        }
    }

    func report(
        _ state: TerminalRuntimeState,
        source: TerminalRuntimeStateUpdateSource = .runtime
    ) {
        guard reportTracker.shouldReport(state: state, source: source) else {
            return
        }
        onRuntimeStateChange(TerminalRuntimeStateUpdate(
            workspaceID: target.workspace.id,
            instanceID: sessionInstanceID,
            state: state,
            source: source
        ))
    }

    static let runtimeStartFailureReason = TerminalDisconnectReason(
        kind: .runtime,
        message: "terminal runtime failed to initialize"
    )

    static let initialViewportFailureReason = TerminalDisconnectReason(
        kind: .runtime,
        message: "terminal viewport failed to initialize"
    )
}
