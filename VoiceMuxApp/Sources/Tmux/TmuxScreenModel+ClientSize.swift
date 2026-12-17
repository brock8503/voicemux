import Foundation

extension TmuxScreenModel {
    func connect(viewport: TmuxControlViewport) {
        initialViewport = viewport
        let initialSize = TmuxSessionController.ClientSize(
            cols: UInt32(viewport.columns),
            rows: UInt32(viewport.rows)
        )
        lastSubmittedClientSize = initialSize
        if viewportIsStable { lastStableClientSize = initialSize }
        clientSizeDebouncer.seed(initialSize)
        report(currentRuntimeState(for: session?.state ?? .attaching, connecting: true))
        session?.connect(viewport: viewport)
    }

    func prepareInitialViewport(
        size: CGSize,
        scale: CGFloat,
        claimActiveViewport: Bool = false
    ) {
        guard !stopped else { return }
        guard let runtime else { return }
        let turned = lastViewportPointSize.map { $0.width != size.width } ?? false
        lastViewportPointSize = size
        lastViewportScale = scale

        do {
            guard let measurement = try runtime.measureTmuxViewportLayout(
                size: size,
                scale: scale
            ) else {
                return
            }
            let isFirstMeasurement = session?.viewportMeasurement == nil
            session?.updateViewportMeasurement(measurement)
            guard !isPreviewingTerminalFontSize || initialViewport == nil else { return }
            if initialViewport != nil,
               holdsAlternateRowsThroughTurn(turned: turned, claim: claimActiveViewport) { return }
            let policy = clientSizePolicy(for: measurement, viewportHeight: size.height)
            terminalScreenAdapter.setAlternateScreenRows(policy.rowsOnAlternateScreen)
            if initialViewport == nil {
                guard !isFirstMeasurement else { return connectAfterLayout() }
                connect(viewport: Self.viewport(measurement.controlViewport, size: policy.clientSize))
            } else {
                _ = submitClientSizeIfChanged(policy.clientSize, claimActiveViewport: claimActiveViewport)
            }
        } catch {
            startupFailure = String(describing: error)
            report(.disconnected(Self.initialViewportFailureReason))
        }
    }

    /// The screen lays its terminal out a row of the measured cell height below its top bar, so a first measurement,
    /// taken before it had one, is rows taller than the terminal laid out next: attached at it, the attach sent tmux a
    /// second size just after ready, which paused and recaptured every pane. The connect waits for the next size, or
    /// goes at the last one should none come.
    private func connectAfterLayout() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, self.initialViewport == nil, let size = self.lastViewportPointSize,
                  let scale = self.lastViewportScale else { return }
            self.prepareInitialViewport(size: size, scale: scale)
        }
    }

    /// The size policy for the `measurement` of a terminal `viewportHeight` points tall: its columns, and its rows
    /// (the rows the screen shows, without its chrome) made taller by the tall screen's factor; on the alternate
    /// screen, the rows that end above the toolbar's keys (`TmuxClientSizePolicy.altRows`).
    private func clientSizePolicy(
        for measurement: GhosttyTerminalViewportMeasurement,
        viewportHeight: CGFloat
    ) -> TmuxClientSizePolicy {
        let viewport = measurement.controlViewport
        screenColumns = Int(viewport.columns)
        // With the keyboard up, the rows above it (`noteBottomCover`); only a full-screen program takes them.
        let bottomCover = Double(self.bottomCover)
        let altRowsAboveKeyboard = Self.altRows(for: measurement, viewportHeight: Double(viewportHeight) - bottomCover)
        let policy = TmuxClientSizePolicy(
            visibleRows: UInt32(viewport.rows),
            columns: UInt32(viewport.columns),
            factor: TmuxClientSizePolicy.effectiveFactor(
                setting: currentTerminalSettings.effectiveTallScreenFactor,
                enabled: tallScreenEnabled
            ),
            altRows: altRowsAboveKeyboard,
            focusedPaneOnAlternateScreen: alternateScreenMonitor.isActivePaneOnAlternateScreen,
            isSplit: shownWindowIsSplit ?? carriedWindowIsSplit ?? true,
            isKeyboardCovering: bottomCover > 0,
            widthPercent: currentTerminalSettings.terminalWidthPercent
        )
        if policy != clientSizePolicy {
            clientSizePolicy = policy
            session?.noteClientSizePolicy(policy)
            VoiceMuxLog.info(.tmux, "clientSize.policy", [
                "cols": policy.columns,
                "visible_rows": policy.visibleRows,
                "rows": policy.rows,
                "factor": policy.factor,
                "tall": policy.isTall,
                "alt": policy.focusedPaneOnAlternateScreen ? 1 : 0,
                "alt_rows": policy.altRows ?? 0,
                "split": policy.isSplit ? 1 : 0,
                "keyboard": policy.isKeyboardCovering ? 1 : 0,
                "width_percent": policy.widthPercent
            ])
        }
        return policy
    }

    /// The alternate screen's rows for the `measurement` of a terminal `viewportHeight` points tall: those that end
    /// above the toolbar's keys (`TmuxClientSizePolicy.altRows`).
    private static func altRows(
        for measurement: GhosttyTerminalViewportMeasurement,
        viewportHeight: Double
    ) -> UInt32? {
        let cellHeight = measurement.cellMetrics.pointHeight
        return TmuxClientSizePolicy.altRows(
            viewportHeight: viewportHeight,
            cellHeight: Double(cellHeight),
            gridShift: Double(TerminalTopOverscan.gridShift(
                cellHeight: cellHeight, scale: CGFloat(measurement.cellMetrics.contentScale)
            )),
            toolbarTopPadding: Double(GhosttyTerminalCoverModel.toolbarTopPadding),
            visibleRows: UInt32(measurement.controlViewport.rows)
        )
    }

    /// This session's screen says how far the keyboard covers its terminal (0 with it down, or the screen behind
    /// another): a full-screen program shown here gets the rows above it, through the settling wait as any new size.
    /// The shell's screen never resizes for it.
    func noteBottomCover(_ points: CGFloat) {
        let points = points.isFinite ? max(points, 0) : 0
        guard points != bottomCover else { return }
        if noteBottomCoverThroughTurn(points) { return }
        bottomCover = points
        noteSettledCover(points)
        guard alternateScreenMonitor.isActivePaneOnAlternateScreen else { return }
        resubmitClientSize()
    }

    /// The shown window's active pane went to or left its alternate screen (`isActivePaneOnAlternateScreen`): its
    /// size goes again. Asked on every change of the panes' flags or the topology; only a change resubmits.
    func noteActivePaneAlternateScreen() {
        let now = alternateScreenMonitor.isActivePaneOnAlternateScreen
        guard now != isActivePaneOnAlternateScreen else { return }
        isActivePaneOnAlternateScreen = now
        resubmitClientSize()
    }

    /// The shown window in `topology` went to or left a split: its size goes again, through the settling wait.
    /// A topology with no shown window (the publisher's first nil) leaves it unknown.
    func updateShownWindowSplit(_ topology: TmuxSessionController.TopologySnapshot?) {
        guard let shown = TmuxAlternateScreenMonitor.shownPanes(in: topology) else { return }
        let isSplit = shown.paneIDs.count > 1
        guard isSplit != shownWindowIsSplit else { return }
        shownWindowIsSplit = isSplit
        onShownWindowSplit?(isSplit)
        resubmitClientSize()
    }

    /// The size for the last measured viewport again, as the policy now has it.
    func resubmitClientSize() {
        guard let lastViewportPointSize, let lastViewportScale else { return }
        prepareInitialViewport(size: lastViewportPointSize, scale: lastViewportScale)
    }

    /// The single host authority for this control connection's client grid.
    /// Record before queueing so repeated pane layouts cannot enqueue duplicate
    /// controller work while the first submission is still pending. A changed
    /// size waits for the screen to settle (`TmuxClientSizeDebouncer`); a claim
    /// of the active viewport goes at once.
    @discardableResult
    func submitClientSizeIfChanged(
        _ size: TmuxSessionController.ClientSize,
        claimActiveViewport: Bool = false
    ) -> Bool {
        guard !stopped, let controller = session?.controller else { return false }
        let sizeChanged = size != lastSubmittedClientSize
        guard sizeChanged || claimActiveViewport else { return false }
        if sizeChanged {
            lastSubmittedClientSize = size
            if viewportIsStable { lastStableClientSize = size }
        }
        clientSizeDebouncer.request(size, claimActiveViewport: claimActiveViewport)
        return true
    }

    /// The one place a client size goes to tmux.
    func sendClientSize(_ size: TmuxSessionController.ClientSize, claimActiveViewport: Bool) {
        guard !stopped, let controller = session?.controller else { return }
        controller.setClientSize(
            cols: size.cols,
            rows: size.rows,
            claimActiveViewport: claimActiveViewport
        )
        onClientSizeSent?(size)
    }

    func setViewportStability(_ stable: Bool) {
        viewportIsStable = stable
        if stable { lastStableClientSize = lastSubmittedClientSize }
    }
}
