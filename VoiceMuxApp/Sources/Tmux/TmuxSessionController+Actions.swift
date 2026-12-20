import Foundation
import GhosttyKit
import OSLog

extension TmuxSessionController {
    /// One retained reference to ControlClient's canonical pane terminal.
    /// Ownership transfers from the writer queue to MainActor exactly once.
    final class RetainedPaneTerminal: @unchecked Sendable {
        let paneID: TmuxPaneID
        let handle: ghostty_terminal_t

        fileprivate init(paneID: TmuxPaneID, handle: ghostty_terminal_t) {
            self.paneID = paneID
            self.handle = handle
        }

        deinit {
            ghostty_terminal_release(handle)
        }
    }

    /// Handles one action from GhosttyKit's tmux client; internal for tests.
    func handleAction(_ action: ghostty_tmux_action_s) {
        preconditionOnWriterQueue()
        // Anything else main hears of comes after the topology tmux sent before it, as it did.
        if action.tag != GHOSTTY_TMUX_ACTION_TOPOLOGY { publishPendingTopology() }
        switch action.tag {
        case GHOSTTY_TMUX_ACTION_EXIT:
            handleExit(action.value.exit)

        case GHOSTTY_TMUX_ACTION_TOPOLOGY:
            handleTopology(action.value.topology)

        case GHOSTTY_TMUX_ACTION_PANE_CHANGED:
            handlePaneChanged(action.value.pane_change)

        case GHOSTTY_TMUX_ACTION_COMMAND_COMPLETE:
            handleCommandCompletion(action.value.command)

        case GHOSTTY_TMUX_ACTION_INPUT_FAILED:
            _ = decodeTmuxString(action.value.input_failure)
            DispatchQueue.main.async { self.callbacks.onRequestFailed(.sendInput) }

        case GHOSTTY_TMUX_ACTION_HISTORY_TRUNCATED:
            logHistoryTruncation(action.value.history_truncation)

        case GHOSTTY_TMUX_ACTION_SUBSCRIPTION_CHANGED:
            // The bytes are borrowed for this callback only.
            let change = action.value.subscription_change
            let name = decodeTmuxString(change.name)
            let value = decodeTmuxString(change.value)
            DispatchQueue.main.async { self.callbacks.onSubscriptionChanged(name, value) }

        default:
            // A GhosttyKit newer than this app reports something it doesn't know yet. The session goes on, so
            // the app and the framework needn't move in lockstep.
            VoiceMuxLog.warning(.tmux, "action.unknown", ["tag": action.tag.rawValue])
        }
    }

    /// tmux ended the client: whatever waits on it fails, and the state says why it ended.
    private func handleExit(_ exit: ghostty_tmux_exit_action_s) {
        failOutstandingPaneDirectoryQueries(with: .sessionUnavailable)
        failOutstandingCommandReplies()
        failOutstandingTrackedInput()
        deferredNavigationIntent = nil
        successfulMutationRequiredAfterRevision = nil
        viewportClaimAwaitingTopology = false
        endRenderHoldTracking()
        endClearWakes()
        let detail = decodeTmuxString(exit.detail)
        VoiceMuxLog.info(.tmux, "exit", ["reason": exit.reason.rawValue, "detail": detail])
        switch exit.reason {
        case GHOSTTY_TMUX_EXIT_UNSUPPORTED_VERSION:
            publishState(.closed(.unsupportedVersion(detail)))
        case GHOSTTY_TMUX_EXIT_SERVER:
            publishState(.detached(.serverExited(detail.isEmpty ? nil : detail)))
        default:
            publishState(.detached(.channelAborted))
        }
    }

    /// The pane's history capture was too large to keep; it's captured again with fewer rows, and the rows above
    /// them are lost, so a reconnect's anchor up there can't be found.
    private func logHistoryTruncation(_ truncation: ghostty_tmux_history_truncated_s) {
        VoiceMuxLog.warning(.terminal, "history.dropped", [
            "reason": "reply_too_large", "pane": truncation.pane_id,
            "requested_rows": truncation.requested_rows, "kept_rows": truncation.kept_rows,
            "bytes": truncation.dropped_bytes,
        ])
    }

    private func handleTopology(_ action: ghostty_tmux_topology_action_s) {
        preconditionOnWriterQueue()
        guard let accumulator = visitTopology(action.view) else { return }

        let reportedSessionName = decodeTmuxString(action.session_name)
        followSessionRename(reportedSessionName, windowIDs: Set(accumulator.windows.map(\.id)))
        let snapshot = TopologySnapshot(
            sessionName: sessionRename?.to ?? reportedSessionName,
            windows: accumulator.windows,
            panes: accumulator.panes,
            activeWindowID: accumulator.windows.first(where: \.active)?.id
        )
        let previousPaneIDs = Set(topology?.panes.map(\.id) ?? [])
        let previousActivePaneID = activePaneID(in: topology)
        let nextPaneIDs = Set(snapshot.panes.map(\.id))
        let removed = previousPaneIDs.subtracting(nextPaneIDs).sorted()
        topology = snapshot
        topologyRevision &+= 1
        clearScanner.setPaneRows(Dictionary(snapshot.panes.map { ($0.id, Int($0.rows)) }, uniquingKeysWith: { $1 }))
        clearSatisfiedMutationBarrier()
        clearSatisfiedViewportClaim()

        if previousActivePaneID != nil, let active = activePaneID(in: snapshot), active != previousActivePaneID {
            logPassthroughs(of: active, at: "switch")
        }
        forgetRemovedPanes(removed)
        queueTopologyForMain(snapshot, removed: removed)
        admitDeferredMutationsIfPossible()
        applyZoomDecisions(to: snapshot)
    }

    /// The topology's windows and panes, or nil when the client couldn't read them, which fails the client.
    private func visitTopology(_ view: ghostty_tmux_topology_view_t) -> TopologyAccumulator? {
        var accumulator = TopologyAccumulator()
        let visitResult = withUnsafeMutablePointer(to: &accumulator) { accumulator in
            ghostty_tmux_topology_visit(
                view,
                UnsafeMutableRawPointer(accumulator),
                { userdata, record in
                    guard let userdata, let record else { return }
                    userdata.assumingMemoryBound(to: TopologyAccumulator.self)
                        .pointee.append(record.pointee)
                }
            )
        }
        guard visitResult == GHOSTTY_TMUX_RESULT_OK else {
            handleClientFailure(visitResult)
            return nil
        }
        return accumulator
    }

    /// A rename in flight follows the session while tmux reports it under the old name with the same windows.
    private func followSessionRename(_ reportedSessionName: String, windowIDs reportedWindowIDs: Set<TmuxWindowID>) {
        if let rename = sessionRename {
            if rename.from == reportedSessionName, !rename.windowIDs.isDisjoint(with: reportedWindowIDs) {
                sessionRename?.windowIDs = reportedWindowIDs
            } else {
                sessionRename = nil
            }
        }
    }

    /// Everything kept for panes the topology no longer has.
    private func forgetRemovedPanes(_ removed: [TmuxPaneID]) {
        for paneID in removed {
            loggedPassthroughBreaks.removeValue(forKey: paneID)
            retainedPaneIDs.remove(paneID)
            surfacesByPaneID.removeValue(forKey: paneID)
            renderHolds.removeValue(forKey: paneID)
            renderHoldGenerations.removeValue(forKey: paneID)
            forgetClearWake(of: paneID)
            kittyUploadScanner.forget(paneID)
            passthroughFilter.forget(paneID)
            passthroughCutsToLog.removeValue(forKey: paneID)
            clearScanner.forget(paneID)
            if let kittyImageKeeping, let kittyCacheScope { kittyImageKeeping.cache.dropPane(paneID, scope: kittyCacheScope) }
        }
    }

    /// The controller is ready; main hears of the topology with the panes it removed, now or when the feed ends.
    private func queueTopologyForMain(_ snapshot: TopologySnapshot, removed: [TmuxPaneID]) {
        let didBecomeReady = state != .ready
        VoiceMuxLog.info(.tmux, "topology", [
            "windows": snapshot.windows.count, "panes": snapshot.panes.count, "removed": removed.count,
            "revision": topologyRevision, "first": didBecomeReady,
        ])
        if didBecomeReady { VoiceMuxLog.info(.tmux, "state", ["state": "ready"]) }
        state = .ready
        let published = PendingTopology(
            snapshot: snapshot,
            removed: (pendingTopology?.removed ?? []) + removed,
            becameReady: pendingTopology?.becameReady == true || didBecomeReady
        )
        pendingTopology = published
        if !isFeeding { publishPendingTopology() }
    }

    func publishPendingTopology() {
        preconditionOnWriterQueue()
        guard let pending = pendingTopology else { return }
        pendingTopology = nil
        DispatchQueue.main.async {
            if pending.becameReady { self.callbacks.onState(.ready) }
            for paneID in pending.removed { self.callbacks.onPaneRemoved(paneID) }
            self.callbacks.onTopology(pending.snapshot)
        }
    }

    /// Runs inside the client's topology callback, which it makes before
    /// queueing its own commands that load the topology's new panes: every
    /// zoom submitted here reaches tmux first, so each pane is loaded once, at
    /// the size it is shown at. The enclosing pump drains them.
    private func applyZoomDecisions(to topology: TopologySnapshot) {
        preconditionOnWriterQueue()
        ownedZoomWindowIDs.formIntersection(topology.windows.map(\.id))
        applyZoomDefault(afterSettingChange: false)
        if !didQueryZoomMarks {
            didQueryZoomMarks = true
            admitZoomMarksQuery()
        }
        // A zoom of VoiceMux's that the topology shows gone is forgotten only if
        // tmux, when the forget runs, also finds it gone.
        for window in topology.windows
        where !window.zoomed
            && ownedZoomWindowIDs.contains(window.id)
            && zoomsInFlight[window.id] == nil {
            guard let group = zoomCommands.forgetAndReadback(windowID: window.id) else { continue }
            _ = admitZoomGroup(group, request: nil) { _ in nil }
        }
    }

    private func handlePaneChanged(_ change: ghostty_tmux_pane_change_s) {
        preconditionOnWriterQueue()
        guard let client else { return }
        let paneID = TmuxPaneID(change.pane_id)
        let opens = change.render_hold && renderHolds[paneID]?.generation != change.render_hold_generation
        let holdEnded = trackRenderHold(of: paneID, held: change.render_hold, generation: change.render_hold_generation)
        let endedAt = ContinuousClock.now
        logPassthroughBreak(of: paneID, client: client)

        if retainedPaneIDs.insert(paneID).inserted {
            var terminal: ghostty_terminal_t?
            let result = ghostty_tmux_client_retain_pane_terminal(
                client,
                paneID.rawValue,
                &terminal
            )
            guard result == GHOSTTY_TMUX_RESULT_OK, let terminal else {
                retainedPaneIDs.remove(paneID)
                DispatchQueue.main.async { self.callbacks.onPaneSurfaceFailed(paneID, nil) }
                return
            }
            logPassthroughs(of: paneID, at: "hydrated")
            let handoff = RetainedPaneTerminal(paneID: paneID, handle: terminal)
            DispatchQueue.main.async { self.callbacks.onPaneTerminal(handoff) }
            return
        }

        // Before the change, so main lays the pane out by none of the update. One that ended opens again after its
        // end, when the change also began the next: the end lays the pane out once (a program drawing every frame in
        // its own update), and the next keeps that layout.
        if opens, !holdEnded { DispatchQueue.main.async { self.callbacks.onPaneSynchronizedUpdate(paneID, true) } }
        paneTerminalChanged(paneID)
        // After the change, so main counts the output before it hears the update ended.
        guard holdEnded else { return }
        let reopens = change.render_hold
        DispatchQueue.main.async {
            self.callbacks.onPaneRenderHoldEnded(paneID, endedAt)
            self.callbacks.onPaneSynchronizedUpdate(paneID, false)
            if reopens { self.callbacks.onPaneSynchronizedUpdate(paneID, true) }
        }
    }

    private func passthroughStats(
        of paneID: TmuxPaneID,
        client: ghostty_tmux_client_t
    ) -> ghostty_tmux_pane_passthrough_stats_s? {
        var stats = ghostty_tmux_pane_passthrough_stats_s()
        guard ghostty_tmux_client_pane_passthrough_stats(client, paneID.rawValue, &stats) == GHOSTTY_TMUX_RESULT_OK
        else { return nil }
        return stats
    }

    /// The pane's passthrough counts (a kitty image upload is one), at debug, when it hydrates or is switched to.
    private func logPassthroughs(of paneID: TmuxPaneID, at moment: String) {
        preconditionOnWriterQueue()
        guard let client, let stats = passthroughStats(of: paneID, client: client) else { return }
        VoiceMuxLog.debug(.tmux, "passthrough", [
            "pane": paneID.rawValue, "at": moment, "begins": stats.begins, "ends": stats.ends,
            "breaks": stats.foreign_escapes, "recaptures_inside": stats.recaptures_inside,
        ])
    }

    /// A passthrough broken by another escape sequence can show its data, such as an image's base64, as text.
    /// Each new break logs a warning with the bytes around the first one, their text masked (see
    /// `passthroughBreakShape`).
    private func logPassthroughBreak(of paneID: TmuxPaneID, client: ghostty_tmux_client_t) {
        guard let stats = passthroughStats(of: paneID, client: client),
              stats.foreign_escapes > loggedPassthroughBreaks[paneID, default: 0]
        else { return }
        loggedPassthroughBreaks[paneID] = stats.foreign_escapes
        let first = withUnsafeBytes(of: stats.first_break) { Array($0.prefix(Int(stats.first_break_len))) }
        VoiceMuxLog.warning(.tmux, "passthrough.broken", [
            "pane": paneID.rawValue, "breaks": stats.foreign_escapes, "begins": stats.begins, "ends": stats.ends,
            "first": Self.passthroughBreakShape(first),
        ])
    }

    /// The bytes around a passthrough's break with their content masked: escapes and control bytes are written out
    /// and the two bytes after each escape (which name the sequence) kept, but other text becomes `*`, so terminal
    /// content can't reach the log.
    static func passthroughBreakShape(_ bytes: [UInt8]) -> String {
        var shape = ""
        var keep = 0
        for byte in bytes {
            if byte == 0x1b {
                shape += "\\e"
                keep = 2
            } else if byte < 0x20 || byte == 0x7f {
                shape += "\\x" + String(byte, radix: 16, uppercase: true).leftPadded(to: 2)
                keep = 0
            } else if keep > 0, byte < 0x80 {
                shape.unicodeScalars.append(UnicodeScalar(byte))
                keep -= 1
            } else {
                shape += "*"
                keep = 0
            }
        }
        return shape
    }

    func paneTerminalChanged(_ paneID: TmuxPaneID) {
        clearChangeGate.changed(paneID)
        guard redrawPane(paneID) else { return }

        paneChangeCoalescer.paneChanged(paneID, isActive: activePaneID(in: topology) == paneID)
    }

    /// Wakes the pane's renderer. False when its surface failed and was dropped.
    @discardableResult
    func redrawPane(_ paneID: TmuxPaneID) -> Bool {
        guard let surface = surfacesByPaneID[paneID] else { return true }
        if clearWakeHolds.withholds(paneID) { return true }
        let result = ghostty_terminal_surface_terminal_changed(surface.value)
        guard result == GHOSTTY_TERMINAL_SURFACE_RESULT_OK else {
            surfacesByPaneID.removeValue(forKey: paneID)
            DispatchQueue.main.async { self.callbacks.onPaneSurfaceFailed(paneID, surface) }
            return false
        }
        return true
    }
}

private struct TopologyAccumulator {
    var windows: [TmuxSessionController.WindowInfo] = []
    var panes: [TmuxSessionController.PaneInfo] = []

    mutating func append(_ record: ghostty_tmux_topology_record_s) {
        switch record.tag {
        case GHOSTTY_TMUX_TOPOLOGY_WINDOW:
            let window = record.value.window
            windows.append(TmuxSessionController.WindowInfo(
                id: TmuxWindowID(window.id),
                name: decodeTmuxString(window.name),
                active: window.active,
                zoomed: window.zoomed,
                width: Self.uint32(window.width),
                height: Self.uint32(window.height),
                activePaneID: TmuxPaneID(window.active_pane_id)
            ))
        case GHOSTTY_TMUX_TOPOLOGY_PANE:
            let pane = record.value.pane
            panes.append(TmuxSessionController.PaneInfo(
                id: TmuxPaneID(pane.id),
                windowID: TmuxWindowID(pane.window_id),
                x: Self.uint32(pane.x),
                y: Self.uint32(pane.y),
                width: Self.uint32(pane.width),
                height: Self.uint32(pane.height),
                columns: Self.uint32(pane.columns),
                rows: Self.uint32(pane.rows),
                currentCommand: decodeTmuxString(pane.current_command),
                currentPath: decodeTmuxString(pane.current_path),
                phase: pane.phase == GHOSTTY_TMUX_PANE_LIVE ? .live : .hydrating
            ))
        default:
            break
        }
    }

    private static func uint32(_ value: Int) -> UInt32 {
        UInt32(clamping: value)
    }
}

private extension String {
    func leftPadded(to width: Int) -> String {
        String(repeating: "0", count: max(0, width - count)) + self
    }
}
