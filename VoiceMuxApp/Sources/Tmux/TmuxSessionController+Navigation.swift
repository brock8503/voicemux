import Foundation
import GhosttyKit
import OSLog

extension TmuxSessionController {
    func submitNavigation(_ intent: NavigationIntent) {
        preconditionOnWriterQueue()
        guard !awaitingTopologyMutationSettlement else {
            deferredNavigationIntent = intent
            return
        }
        deferredNavigationIntent = nil
        evaluateNavigation(intent, drainOutbound: true)
    }

    /// Submits the zoom changes the multi-pane zoom default asks of the
    /// current topology's windows, one command line per window. They change
    /// no window's panes or selection, so navigation doesn't wait for them.
    func applyZoomDefault(afterSettingChange: Bool) {
        preconditionOnWriterQueue()
        guard let topology,
              let windowIDs = zoomDefault?.windowIDsNeedingChange(
                  in: topology,
                  zoomingWindowIDs: Set(zoomsInFlight.keys),
                  afterSettingChange: afterSettingChange
              ),
              let zoomsWindows = zoomDefault?.isEnabled
        else { return }
        for windowID in windowIDs {
            defaultZoomsBeforeChoices?[windowID] = zoomsWindows
            _ = admitZoomGroup(
                zoomsWindows
                    ? zoomCommands.ensureZoomed(windowID: windowID)
                    : zoomCommands.ensureUnzoomed(windowID: windowID),
                request: .zoomPane,
                completion: { _ in .unsettledAction(.zoomPane) }
            )
        }
    }

    func clearSatisfiedMutationBarrier() {
        preconditionOnWriterQueue()
        guard let requiredRevision = successfulMutationRequiredAfterRevision,
              topologyRevision > requiredRevision
        else { return }
        successfulMutationRequiredAfterRevision = nil
    }

    func clearSatisfiedViewportClaim() {
        preconditionOnWriterQueue()
        if activeViewportMatchesClientSize {
            viewportClaimAwaitingTopology = false
        }
    }

    func admitDeferredMutationsIfPossible() {
        preconditionOnWriterQueue()
        guard !awaitingTopologyMutationSettlement else { return }
        guard let deferredNavigationIntent else { return }
        self.deferredNavigationIntent = nil
        // Native command admission is callback-safe. Outbound consume is not;
        // the enclosing pump drains once after feed returns.
        evaluateNavigation(deferredNavigationIntent, drainOutbound: false)
    }

    private func evaluateNavigation(
        _ intent: NavigationIntent,
        drainOutbound: Bool
    ) {
        switch intent {
        case .pane(let paneID):
            enqueuePaneSelection(
                paneID,
                drainOutbound: drainOutbound
            )
        case .window(let windowID, let preferredPaneID):
            enqueueWindowSelection(
                windowID: windowID,
                preferredPaneID: preferredPaneID,
                drainOutbound: drainOutbound
            )
        case .zoom(let paneID, let desired, let byUser):
            enqueueSetPaneZoomed(
                paneID,
                desired: desired,
                byUser: byUser,
                drainOutbound: drainOutbound
            )
        }
    }

    func window(containing paneID: TmuxPaneID) -> WindowInfo? {
        guard let topology,
              let pane = topology.panes.first(where: { $0.id == paneID })
        else { return nil }
        return topology.windows.first(where: { $0.id == pane.windowID })
    }

    private func enqueueSetPaneZoomed(
        _ paneID: TmuxPaneID,
        desired: Bool,
        byUser: Bool,
        drainOutbound: Bool
    ) {
        guard let topology,
              let pane = topology.panes.first(where: { $0.id == paneID }),
              let window = topology.windows.first(where: { $0.id == pane.windowID })
        else {
            reportRequestFailure(.zoomPane)
            return
        }
        let claimedViewport = admitActiveViewportClaimIfNeeded()
        let hasSibling = topology.panes.contains {
            $0.windowID == window.id && $0.id != paneID
        }
        // While a zoom command line for the window is unanswered, the topology
        // isn't the zoom tmux will have when this one runs.
        let matches = window.zoomed == desired && zoomsInFlight[window.id] == nil
        guard (!desired || hasSibling), !matches else {
            if claimedViewport, drainOutbound { _ = self.drainOutbound() }
            return
        }
        // A pinch zooms in on the pane it is given, which the screen passes as the active one.
        let group = switch (desired, byUser) {
        case (true, true): zoomCommands.userZoomed(windowID: window.id, paneID: paneID)
        case (true, false): zoomCommands.ensureZoomed(windowID: window.id, paneID: paneID)
        case (false, true): zoomCommands.userUnzoomed(windowID: window.id)
        case (false, false): zoomCommands.ensureUnzoomed(windowID: window.id)
        }
        guard admitZoomGroup(
            group,
            request: .zoomPane,
            // A pinch changes no pane or selection, so the next gesture need not wait for its topology:
            // a pinch out right after a pinch in still goes, and the last gesture decides.
            completion: { _ in
                byUser ? .unsettledAction(.zoomPane) : .action(.zoomPane, topologyRevisionAtSubmission: topologyRevision)
            }
        ) else { return }
        if drainOutbound { _ = self.drainOutbound() }
    }

    func enqueuePaneClosure(_ paneID: TmuxPaneID) {
        preconditionOnWriterQueue()
        guard !awaitingTopologyMutationSettlement else {
            reportRequestFailure(.closePane)
            return
        }
        guard let topology,
              let pane = topology.panes.first(where: { $0.id == paneID }),
              let window = topology.windows.first(where: { $0.id == pane.windowID })
        else {
            reportRequestFailure(.closePane)
            return
        }
        _ = admitActiveViewportClaimIfNeeded()

        guard zoomAfterSentLines(of: window) else {
            submitCommandOnWriter(
                command: "kill-pane -t %\(paneID.rawValue)",
                request: .closePane,
                drainOutbound: true
            )
            return
        }
        // tmux unzooms a window to close one of its panes, so the line zooms
        // it again. Only the kill is the user's request: if it closes the
        // window, what follows has nothing to act on and fails unseen.
        let paneCount = topology.panes.lazy.filter { $0.windowID == window.id }.count
        guard admitZoomGroup(
            zoomCommands.closePaneOfZoomedWindow(
                paneID: paneID,
                windowID: window.id,
                leavesSeveralPanes: paneCount > 2
            ),
            request: .closePane,
            completion: { index in
                index == 0 ? .action(.closePane, topologyRevisionAtSubmission: topologyRevision) : nil
            }
        ) else { return }
        _ = drainOutbound()
    }

    func enqueueWindowClosure(_ windowID: TmuxWindowID) {
        preconditionOnWriterQueue()
        guard !awaitingTopologyMutationSettlement,
              topology?.windows.contains(where: { $0.id == windowID }) == true
        else {
            reportRequestFailure(.closeWindow)
            return
        }
        _ = admitActiveViewportClaimIfNeeded()
        submitCommandOnWriter(
            command: "kill-window -t @\(windowID.rawValue)",
            request: .closeWindow,
            drainOutbound: true
        )
    }

    private func enqueuePaneSelection(
        _ paneID: TmuxPaneID,
        drainOutbound: Bool
    ) {
        preconditionOnWriterQueue()
        guard let topology,
              let pane = topology.panes.first(where: { $0.id == paneID }),
              let window = topology.windows.first(where: { $0.id == pane.windowID })
        else {
            reportRequestFailure(.selectPane)
            return
        }
        if topology.activeWindowID != window.id {
            enqueueWindowSelection(
                windowID: window.id,
                preferredPaneID: paneID,
                drainOutbound: drainOutbound
            )
            return
        }

        let claimedViewport = admitActiveViewportClaimIfNeeded()
        guard window.activePaneID != paneID else {
            if claimedViewport, drainOutbound { _ = self.drainOutbound() }
            return
        }
        submitPaneSelectionOnWriter(paneID, in: window, request: .selectPane, drainOutbound: drainOutbound)
    }

    private func enqueueWindowSelection(
        windowID: TmuxWindowID,
        preferredPaneID: TmuxPaneID?,
        drainOutbound: Bool
    ) {
        preconditionOnWriterQueue()
        guard let topology,
              let window = topology.windows.first(where: { $0.id == windowID })
        else {
            reportRequestFailure(.selectWindow)
            return
        }
        let paneID = preferredPaneID ?? window.activePaneID
        if topology.activeWindowID == windowID {
            let claimedViewport = admitActiveViewportClaimIfNeeded()
            guard let paneID else {
                if claimedViewport, drainOutbound { _ = self.drainOutbound() }
                return
            }
            guard window.activePaneID != paneID else {
                if claimedViewport, drainOutbound { _ = self.drainOutbound() }
                return
            }
            submitPaneSelectionOnWriter(paneID, in: window, request: .selectWindow, drainOutbound: drainOutbound)
            return
        }

        if let preferredPaneID,
           !topology.panes.contains(where: {
               $0.id == preferredPaneID && $0.windowID == windowID
           }) {
            reportRequestFailure(.selectWindow)
            return
        }
        let commands = Self.crossWindowSelectionCommands(
            windowID: windowID,
            activePaneID: window.activePaneID,
            preferredPaneID: preferredPaneID
        )

        if commands.count == 1 {
            submitCommandOnWriter(
                command: commands[0],
                request: .selectWindow,
                drainOutbound: drainOutbound
            )
        } else {
            submitCommandGroupOnWriter(
                commands: commands,
                request: .selectWindow,
                drainOutbound: drainOutbound
            )
        }
    }

    private var hasOutstandingTopologyMutation: Bool {
        requestsByToken.values.contains {
            guard case .action(let request, _) = $0 else { return false }
            return requestMutatesTopology(request)
        }
    }

    private var hasOutstandingViewportClaim: Bool {
        requestsByToken.values.contains {
            guard case .viewportClaim = $0 else { return false }
            return true
        }
    }

    var activeViewportMatchesClientSize: Bool {
        guard let clientSize,
              let topology,
              let activeWindowID = topology.activeWindowID,
              let activeWindow = topology.windows.first(where: {
                  $0.id == activeWindowID
              })
        else { return false }
        return activeWindow.width == clientSize.cols
            && activeWindow.height == clientSize.rows
    }

    private var awaitingTopologyMutationSettlement: Bool {
        hasOutstandingTopologyMutation
            || successfulMutationRequiredAfterRevision != nil
    }

    func requestMutatesTopology(_ request: Request) -> Bool {
        switch request {
        case .newWindow, .splitPane, .closePane, .closeWindow,
             .selectWindow, .selectPane, .zoomPane, .joinPane, .selectLayout:
            true
        case .copyMode, .setClientSize, .sendInput, .renameWindow, .resizePane,
             .moveWindow, .swapWindow, .renamePane:
            false
        }
    }

    @discardableResult
    func admitActiveViewportClaimIfNeeded() -> Bool {
        admitActiveViewportClaim(force: false)
    }

    @discardableResult
    func admitActiveViewportClaim(force: Bool) -> Bool {
        preconditionOnWriterQueue()
        guard let client,
              outboundSink != nil,
              !shuttingDown,
              let clientSize,
              let topology,
              let activeWindowID = topology.activeWindowID,
              let activeWindow = topology.windows.first(where: {
                  $0.id == activeWindowID
              })
        else { return false }

        let viewportMatches = activeWindow.width == clientSize.cols
            && activeWindow.height == clientSize.rows
        if viewportMatches {
            viewportClaimAwaitingTopology = false
            if !force { return false }
        }
        guard !viewportClaimStillAwaitsTopology(),
              !hasOutstandingViewportClaim
        else { return false }

        // Resolve the current window on tmux so a viewport claim cannot
        // undo navigation while our topology snapshot is still stale.
        let (result, token) = enqueueCommandTokenOnWriter(
            "select-window",
            client: client
        )
        guard result == GHOSTTY_TMUX_RESULT_OK else {
            if result == GHOSTTY_TMUX_RESULT_CLIENT_FAILED
                || result == GHOSTTY_TMUX_RESULT_CLOSED {
                handleClientFailure(result)
            }
            return false
        }
        requestsByToken[token] = .viewportClaim
        return true
    }
}
