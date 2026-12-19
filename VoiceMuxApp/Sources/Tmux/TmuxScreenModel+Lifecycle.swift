import Foundation

extension TmuxScreenModel {
    func setSelected(_ selected: Bool) {
        paneAppMonitor.isSelected = selected
        session?.setSelected(selected)
    }

    func handleAppLifecyclePhase(_ phase: GhosttyAppLifecyclePhase) {
        // Presentation discontinuity handling lives in the renderer
        // (visibility-resume full damage); here we gate drawing.
        session?.setAppActive(phase == .active)
        appLifecyclePhase = phase
        paneAppMonitor.isAppActive = phase == .active
        switch phase {
        case .active: configMonitor?.appDidBecomeActive()
        case .background: configMonitor?.appDidEnterBackground()
        case .inactive: break
        }

        guard phase == .active else { return }
        guard let session, case .ready = session.state else {
            reportForegroundDisconnectedStateIfNeeded()
            return
        }

        Task { [weak self] in
            await self?.handleForegroundActivation()
        }
    }

    private func handleForegroundActivation() async {
        guard !stopped else { return }
        if let session,
           case .ready = session.state,
           let reason = await session.invalidateInactiveTransportOnForeground(
               willInvalidate: { reason in
                   pendingForegroundInactiveReason = reason
               }
           ) {
            if pendingForegroundInactiveReason != nil {
                pendingForegroundInactiveReason = nil
                report(.disconnected(reason), source: .foreground)
            }
            return
        }

        reportForegroundDisconnectedStateIfNeeded()
    }

    private func reportForegroundDisconnectedStateIfNeeded() {
        // Foreground is a reconnect opportunity: re-surface a
        // disconnected state with the foreground source so the root's
        // auto-reconnect policy can act on it (the report tracker
        // re-reports foreground disconnects even when unchanged).
        if let state = foregroundDisconnectedState() {
            report(state, source: .foreground)
        }
    }

    private func foregroundDisconnectedState() -> TerminalRuntimeState? {
        guard let session else {
            return .disconnected(Self.runtimeStartFailureReason)
        }

        switch session.state {
        case .attaching, .syncing, .ready:
            return nil
        case .detached(nil) where !hasLeftInitialState && session.transportFailure == nil:
            // Not attached yet (waiting for its viewport, or still connecting): a connection still to come,
            // not a disconnect.
            return nil
        case .detached, .closed:
            return currentRuntimeState(for: session.state, connecting: false)
        }
    }

    /// Live settings application: updates the runtime's canonical app config
    /// before each retained pane surface re-snapshots it in place.
    func applyTerminalSettings(_ settings: TerminalSettings) throws {
        // Saved settings end a pinch's preview: their size is the one tmux gets.
        isPreviewingTerminalFontSize = false
        guard settings != currentTerminalSettings else { return }
        defer { updateWantsApps() }
        terminalScreenAdapter.setZoomMultipaneWindowsByDefault(
            settings.zoomMultipaneWindowsByDefault
        )
        terminalScreenAdapter.setPredictsTyping(settings.predictsTyping)
        let clientSizeChanged = settings.effectiveTallScreenFactor
            != currentTerminalSettings.effectiveTallScreenFactor
            || settings.terminalWidthPercent != currentTerminalSettings.terminalWidthPercent
        guard !settings.hasSameTerminalAppearance(as: currentTerminalSettings) else {
            currentTerminalSettings = settings
            // A new factor or width is a new client size, through the settling wait as any other.
            if clientSizeChanged, let lastViewportPointSize, let lastViewportScale {
                prepareInitialViewport(size: lastViewportPointSize, scale: lastViewportScale)
            }
            return
        }
        try runtime?.applyTerminalSettings(settings.drawnInTerminal)
        currentTerminalSettings = settings
        session?.applyTerminalConfiguration(theme: settings.theme)
        if let lastViewportPointSize, let lastViewportScale {
            prepareInitialViewport(size: lastViewportPointSize, scale: lastViewportScale)
        }
    }

    /// The font size the terminal draws at now (`TerminalSettings.terminalFontSize`, or the device's default size),
    /// where a pinch to resize text starts.
    var drawnTerminalFontSize: Float32? {
        GhosttyTerminalAppearancePolicy.currentDeviceFontSize(settings: currentTerminalSettings.drawnInTerminal)
    }

    /// Draws the terminal at `fontSize` while a pinch to resize text goes on, and nil at the current settings again.
    /// The runtime takes the font, each pane's surface takes it from the runtime (the app's config alone leaves a
    /// surface drawing its old font in a larger frame), and the viewport is measured again at it, so the panes lay
    /// out and draw at each size as the pinch reaches it; tmux gets no new client size until the pinch's size is
    /// saved (`applyTerminalSettings`), so the pinch resizes the window once, at its end.
    func previewTerminalFontSize(_ fontSize: Float32?) throws {
        guard let runtime else { return }
        var drawn = currentTerminalSettings.drawnInTerminal
        if let fontSize { drawn.fontSize = fontSize }
        try runtime.applyTerminalSettings(drawn)
        session?.applyTerminalConfiguration(theme: currentTerminalSettings.theme)
        isPreviewingTerminalFontSize = fontSize != nil
        resubmitClientSize()
    }

    private func stopAlternateScreenMonitor() {
        alternateScreenObservation = nil
        topChromeObservation = nil
        bottomCover = 0
        session?.onPaneScrollRouteChange = nil
        alternateScreenMonitor.stop()
    }

    func stop(_ reason: TerminalRuntimeStopReason = .sessionEnded) async {
        guard !stopped else { return }
        stopped = true
        clientSizeDebouncer.stop()
        stopAlternateScreenMonitor()
        stateObservation = nil
        transportFailureObservation = nil
        presentationObservation = nil
        stopConfigMonitor()
        debugChannel?.stop()
        // Ended here, so this client's entry goes; one a dropped link leaves behind, the plugin's reader prunes.
        if reason == .sessionEnded { await clientAnnouncer.leave() }
        await tearDown(reason)
    }

    /// Ends this runtime's connection but keeps its pane surfaces and scrollback, so a reconnect can go on showing
    /// the terminal (and let it scroll) until the replacement draws. Nil when there is nothing on screen to keep,
    /// and then the runtime is left as it was, to be stopped as usual.
    ///
    /// The runtime stops reporting and sends nothing more; a later `stop` does nothing. Releasing the returned
    /// terminal frees the surfaces and finishes the shutdown.
    func keepScreenForReconnect() -> GhosttyKeptTerminal? {
        guard !stopped, let session else { return nil }
        let viewport = terminalScreenAdapter.terminalScreenPresentationProjection.viewport
        let surfaceLookup = terminalScreenAdapter.terminalManagedSurfaceLookup
        guard viewport.panes.contains(where: {
            $0.visibleFrame != nil && surfaceLookup.managedSurface(for: $0.id) != nil
        }) else { return nil }
        stopped = true
        clientSizeDebouncer.stop()
        stopAlternateScreenMonitor()
        stateObservation = nil
        transportFailureObservation = nil
        presentationObservation = nil
        stopConfigMonitor()
        debugChannel?.stop()
        isKeepingScreen = true
        // The panes keep drawing after the link closes, so scrolling the kept screen shows.
        session.keepPresentingForKeptScreen()
        // As a dropped connection does: the link closes, the panes and their history stay.
        Task { await session.disconnect() }
        return GhosttyKeptTerminal(
            surfaceLookup: surfaceLookup,
            viewport: viewport,
            onAppActiveChange: { [weak session] in session?.setAppActive($0) },
            scrollPositions: { [weak adapter = terminalScreenAdapter] in
                (adapter?.scrollPositionsByPane() ?? [:]).reduce(into: [:]) { $0[AnyHashable($1.key)] = $1.value }
            },
            onRelease: {
                // The closure holds the model, and with it the surfaces, until the terminal is released.
                Task { await self.releaseKeptScreen() }
            }
        )
    }

    /// Opens this terminal's panes where a kept terminal of the same session had them scrolled.
    /// True while some pane's rows are still to come; `whenSettled` says when they have come, or stopped coming.
    @discardableResult
    func restoreScrollPositions(
        _ positions: [AnyHashable: GhosttyKeptScrollAnchor],
        whenSettled: @escaping (GhosttyManagedSurface.AnchorSettlement) -> Void = { _ in }
    ) -> Bool {
        terminalScreenAdapter.restoreScrollPositions(
            positions.reduce(into: [:]) { result, entry in
                if let paneID = entry.key.base as? TmuxPaneID { result[paneID] = entry.value }
            },
            whenSettled: whenSettled
        )
    }

    /// Calls `fitted` once the window on screen is at this client's width and drawn there, and returns why it
    /// isn't yet; nil, calling nothing, when it is now or there is no session.
    func whenFitted(_ fitted: @escaping () -> Void) -> TmuxScreenFit? {
        session?.whenFitted(fitted)
    }

    private func releaseKeptScreen() async {
        guard isKeepingScreen else { return }
        isKeepingScreen = false
        await tearDown(.replacedByNewAttempt)
    }

    private func tearDown(_ reason: TerminalRuntimeStopReason) async {
        stopConfigMonitor()
        if reason == .sessionEnded {
            terminalScreenAdapter.releaseZoomOwnership()
        }
        terminalScreenAdapter.invalidate()
        if let session {
            await session.shutdown()
        }
        session = nil
        runtime = nil
    }
}
