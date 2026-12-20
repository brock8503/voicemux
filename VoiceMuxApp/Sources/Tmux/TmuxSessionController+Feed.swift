import Foundation
import GhosttyKit
import OSLog

extension TmuxSessionController {
    /// Feeds `received` on the session's queue, then calls `onFed`, however the feed ends.
    func pump(_ received: Data, onFed: (@Sendable () -> Void)? = nil) {
        let enqueuedAt = GhosttyRuntimeTrace.perfStart()
        queue.async { [self, received] in
            defer { onFed?() }
            guard let client, !shuttingDown else { return }
            let applyStart = GhosttyRuntimeTrace.perfStart()
            var stages = FeedStages()
            let data = passthroughFilter.filter(received)
            stages.mark(\.filtered)
            logPassthroughCuts()
            guard !data.isEmpty else { return }
            // Main hears of a clear before the chunk is fed, so it takes the pane's frame before the renderer can
            // draw the cleared screen.
            // A reply's raw text (a capture of a pane that shows tmux's own protocol) only looks like notifications.
            let startsLine = lineFraming.acceptsLine
            let notices = lineFraming.notifications(in: data)
            clearChangeGate.beginChunk()
            let cleared = announceClears(in: notices)
            announceSwitchOutput(in: notices)
            let continued = notePauses(in: notices)
            let sessionsChanged = scanSideChannels(in: notices)
            logHydrationReplies(in: data)
            stages.mark(\.scanned)
            if holdsForOutsideSwitch(data, sessionsChanged: sessionsChanged) {
                if !cleared.isEmpty { DispatchQueue.main.async { self.catchUpClears(cleared) } }
                return
            }
            dropFollowLimits(beforeClearing: cleared)
            var fed = data
            clearSyncHold.rewrite(&fed)
            var result = feedClient(client, openClearSyncHolds(cleared, startsLine: startsLine) + fed)
            stages.mark(\.fed)
            announceFed(cleared: cleared, continued: continued)
            if result == GHOSTTY_TMUX_RESULT_OK { result = feedPendingKittyRestores(to: client) }
            stages.mark(\.restored)
            if state == .attaching {
                publishState(.syncing)
            }
            let outboundBytes = drainOutbound()
            stages.mark(\.drained)
            stages.logIfSlow(
                bytes: data.count, received: received.count, longestLine: passthroughFilter.longestLineInLastChunk
            )
            GhosttyRuntimeTrace.perf(
                "tmuxFeed bytes=\(data.count) wait_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: enqueuedAt, to: applyStart)) apply_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: applyStart)) outbound_bytes=\(outboundBytes) result=\(result)"
            )
            guard result == GHOSTTY_TMUX_RESULT_OK else {
                handleClientFailure(result)
                return
            }
        }
    }

    /// After the feed: Ghostty moved the cleared panes' viewports to the bottom, so a place told after main hears this
    /// stays (`TmuxClearWakeTells`), and main has caught up with their clears once it has run this; the continued
    /// panes' recapture replies, applied with the continue's, are in the terminals.
    private func announceFed(cleared: [TmuxPaneID], continued: [TmuxPaneID]) {
        if !cleared.isEmpty {
            DispatchQueue.main.async {
                self.catchUpClears(cleared)
                for paneID in cleared { self.callbacks.onPaneClearFed(paneID) }
            }
        }
        if !continued.isEmpty {
            DispatchQueue.main.async { for paneID in continued { self.callbacks.onPaneContinued(paneID) } }
        }
    }

    /// Tells main of the chunk's full clears, and of its clears and whole repaints on an alternate screen; returns
    /// the panes the chunk clears on their main screen.
    private func announceClears(in data: Data) -> [TmuxPaneID] {
        let cleared = clearScanner.scan(data)
        let alternateClears = clearScanner.clearsOnAlternateScreen
        for paneID in alternateClears {
            VoiceMuxLog.debug(.terminal, "pane.clearOnAlternateScreen", ["pane": paneID.rawValue])
        }
        let wholeRepaints = clearScanner.repaintsReachingBottom
        for paneID in wholeRepaints {
            VoiceMuxLog.debug(.terminal, "pane.repaintReachedBottom", ["pane": paneID.rawValue])
        }
        if !alternateClears.isEmpty || !wholeRepaints.isEmpty {
            DispatchQueue.main.async {
                for paneID in alternateClears { self.callbacks.onPaneClearedOnAlternateScreen(paneID) }
                for paneID in wholeRepaints { self.callbacks.onPaneRepaintReachedBottom(paneID) }
            }
        }
        if !cleared.isEmpty {
            // Before main hears of it: main ends nothing on the pane's state until it has caught up with the feed.
            unheardClears.add(cleared)
            clearChangeGate.cleared(cleared)
            holdWakes(afterClearing: cleared)
            let scannedAt = ContinuousClock.now
            DispatchQueue.main.async { for paneID in cleared { self.callbacks.onPaneCleared(paneID, scannedAt) } }
        }
        return cleared
    }

    /// Tells main of the first output of a pane a switch made active.
    private func announceSwitchOutput(in data: Data) {
        if let paneID = switchOutputScanner.scan(data) {
            DispatchQueue.main.async { self.callbacks.onPaneSwitchOutput(paneID) }
        }
    }

    /// Follows tmux's pauses in the chunk and tells main of them; returns the panes it continued, which main hears
    /// of after the feed.
    private func notePauses(in data: Data) -> [TmuxPaneID] {
        let paused = pauseScanner.scan(data)
        if !paused.isEmpty {
            // tmux dropped these panes' output from here until the recapture, kitty uploads included: the log
            // tells a picture lost to a pause from one lost some other way.
            for paneID in paused {
                VoiceMuxLog.info(.tmux, "pane.paused", ["pane": paneID.rawValue])
                passthroughFilter.forget(paneID)
                // tmux sends nothing more of the pane until the client resumes it, so nothing after the pause
                // in this chunk is the pane's.
                clearScanner.followTmux(paneID)
            }
            DispatchQueue.main.async { for paneID in paused { self.callbacks.onPanePaused(paneID) } }
        }
        return pauseScanner.continued
    }

    /// The chunk's kitty uploads, sessions changes, session renames and moves; whether tmux said the server's
    /// sessions changed.
    private func scanSideChannels(in data: Data) -> Bool {
        let kittyEvents = kittyUploadScanner.scan(data)
        if !kittyEvents.isEmpty {
            keepKittyUploads(kittyEvents)
            callbacks.onKittyUploads(kittyEvents)
        }
        let sessionsChanged = sessionsChangedScanner.scan(data) > 0
        if sessionsChanged {
            DispatchQueue.main.async { self.callbacks.onSessionsChanged() }
        }
        if let name = sessionRenameScanner.scan(data) {
            if sessionRenameScanner.didSwitch {
                beginOutsideSwitch(to: name)
            } else {
                // Before the chunk's own lines reach main, so a reconnect that tmux ends the client for straight
                // after the rename reattaches by the new name.
                VoiceMuxLog.info(.tmux, "session.renamedByTmux", [:])
                followSession(named: name)
            }
        }
        return sessionsChanged
    }

    /// Feeds the chunk to the client, then tells main where the run of topologies it brought ends.
    func feedClient(_ client: ghostty_tmux_client_t, _ data: Data) -> ghostty_tmux_result_e {
        isFeeding = true
        let result = data.withUnsafeBytes { bytes in
            ghostty_tmux_client_feed(
                client,
                bytes.bindMemory(to: UInt8.self).baseAddress,
                bytes.count
            )
        }
        isFeeding = false
        publishPendingTopology()
        return result
    }

    /// Logs what the passthrough filter took out of each pane, at most every few seconds a pane: another program's
    /// sequences landing in a picture's upload. Counts only.
    private func logPassthroughCuts() {
        let now = ContinuousClock.now
        for (pane, taken) in passthroughFilter.takeCuts() {
            var entry = passthroughCutsToLog[pane] ?? (TmuxPassthroughFilter.Cuts(), nil)
            entry.cuts.sequences += taken.sequences
            entry.cuts.bytes += taken.bytes
            passthroughCutsToLog[pane] = entry
        }
        for (pane, entry) in passthroughCutsToLog where entry.cuts.sequences > 0 {
            if let since = entry.since, now - since < .seconds(5) { continue }
            VoiceMuxLog.info(.tmux, "passthrough.foreignCut", [
                "pane": pane.rawValue, "sequences": entry.cuts.sequences, "bytes": entry.cuts.bytes,
            ])
            passthroughCutsToLog[pane] = (TmuxPassthroughFilter.Cuts(), now)
        }
    }

    @discardableResult
    func drainOutbound() -> Int {
        preconditionOnWriterQueue()
        guard let client, let outboundSink else { return 0 }
        var bytes = ghostty_tmux_bytes_s()
        let result = ghostty_tmux_client_outbound(client, &bytes)
        guard result == GHOSTTY_TMUX_RESULT_OK else {
            handleClientFailure(result)
            return 0
        }
        guard bytes.len > 0 else { return 0 }
        guard let pointer = bytes.ptr else {
            handleClientFailure(GHOSTTY_TMUX_RESULT_CLIENT_FAILED)
            return 0
        }

        let owned = Data(bytes: pointer, count: bytes.len)
        let consumeResult = ghostty_tmux_client_consume(client, bytes.len)
        guard consumeResult == GHOSTTY_TMUX_RESULT_OK else {
            handleClientFailure(consumeResult)
            return 0
        }
        hydrationReplies.noteOutbound(owned)
        outboundSink(owned)
        return owned.count
    }
}

/// Where a chunk's apply spent its time (`pump`): the passthrough filter and the scanners after it, Ghostty's feed,
/// the kitty restores and relists fed after it, and the outbound drain. Logged only for an apply slower than `slow`,
/// with durations and sizes alone: the bytes fed, the bytes received before the filter, and the longest line the
/// filter finished (a picture upload's line, held over many chunks, is read whole in the one that ends it).
struct FeedStages {
    static let slowNanos: UInt64 = 50_000_000
    let start = GhosttyRuntimeTrace.nowNanos()
    var filtered: UInt64 = 0
    var scanned: UInt64 = 0
    var fed: UInt64 = 0
    var restored: UInt64 = 0
    var drained: UInt64 = 0

    mutating func mark(_ stage: WritableKeyPath<FeedStages, UInt64>) {
        self[keyPath: stage] = GhosttyRuntimeTrace.nowNanos()
    }

    func logIfSlow(bytes: Int, received: Int, longestLine: Int) {
        guard drained &- start >= Self.slowNanos else { return }
        func span(_ from: UInt64, _ end: UInt64) -> String {
            GhosttyRuntimeTrace.elapsedMilliseconds(from: from, to: end)
        }
        VoiceMuxLog.debug(.terminal, "tmuxFeed.slow", [
            "bytes": bytes, "received": received, "longest_line": longestLine, "scan_ms": span(start, scanned),
            "filter_ms": span(start, filtered), "scanners_ms": span(filtered, scanned), "feed_ms": span(scanned, fed),
            "restore_ms": span(fed, restored), "drain_ms": span(restored, drained), "total_ms": span(start, drained)
        ])
    }
}
