import Foundation
import GhosttyKit

extension TmuxSessionController {
    static let clearWakeCap = DispatchTimeInterval.nanoseconds(Int(TmuxClearWakeHolds.cap / .nanoseconds(1)))

    /// The chunk about to be fed clears these panes' screens and history: their renderer wakes wait until main has
    /// heard of the clear (`clearHeard`), `TmuxClearWakeHolds.cap` at most, so main holds the frame they show first.
    func holdWakes(afterClearing panes: [TmuxPaneID]) {
        let now = ContinuousClock.now
        for paneID in panes where surfacesByPaneID[paneID] != nil {
            clearSyncHold.hold([paneID])
            guard let generation = clearWakeHolds.begin(paneID, at: now) else { continue }
            let item = DispatchWorkItem { [weak self] in self?.capClearWake(of: paneID, generation: generation) }
            clearWakeTimers.updateValue(item, forKey: paneID)?.cancel()
            queue.asyncAfter(deadline: .now() + Self.clearWakeCap, execute: item)
        }
    }

    /// The chunk about to be fed clears these panes' history. A follow limit (`GhosttyManagedSurface.followLimitRow`)
    /// is a row of that history: the clear moves it to the top of what is left rather than dropping it, and the
    /// reprint would stop the viewport there. Main drops it when it hears of the clear, but a stalled main hears after
    /// the feed, and the pane went from its rest in the grid to row 1. Dropping it asks for no frame.
    func dropFollowLimits(beforeClearing panes: [TmuxPaneID]) {
        for paneID in panes {
            guard let surface = surfacesByPaneID[paneID] else { continue }
            var set = false
            _ = ghostty_terminal_surface_set_follow_limit(surface.value, false, 0, &set)
        }
    }

    /// Main heard of `paneID`'s clear and held what it shows: its renderer may draw.
    func clearHeard(_ paneID: TmuxPaneID) {
        queue.async { [self] in
            guard let released = clearWakeHolds.heard(paneID, at: .now) else { return }
            clearWakeTimers.removeValue(forKey: paneID)?.cancel()
            if released.wake { redrawPane(paneID) }
            endClearSyncHold(of: paneID)
        }
    }

    /// Main heard of a change of `paneID`, scrolled up over a clear: the renderer may draw if the change holds output
    /// fed after the clear's chunk, the reprint that puts the place back. False, still waiting, for the clear's own.
    func reprintHeard(_ paneID: TmuxPaneID) -> Bool {
        guard clearChangeGate.changedSinceClear(paneID) else { return false }
        clearHeard(paneID)
        return true
    }

    /// The cap ran out before main heard of the clear: the pane draws now, and the log says how long it waited.
    private func capClearWake(of paneID: TmuxPaneID, generation: UInt64) {
        guard !shuttingDown, let released = clearWakeHolds.release(paneID, generation: generation, at: .now) else {
            return
        }
        clearWakeTimers.removeValue(forKey: paneID)
        VoiceMuxLog.info(.terminal, "pane.clearWakeCapped", [
            "pane": paneID.rawValue,
            "withheld_ms": String(format: "%.1f", released.heldFor / .milliseconds(1)),
            "wake": released.wake
        ])
        if released.wake { redrawPane(paneID) }
        endClearSyncHold(of: paneID)
    }

    /// `paneID` went: nothing waits for it, and its cap doesn't fire.
    func forgetClearWake(of paneID: TmuxPaneID) {
        clearWakeHolds.forget(paneID)
        clearChangeGate.forget(paneID)
        clearSyncHold.forget(paneID)
        clearWakeTimers.removeValue(forKey: paneID)?.cancel()
    }

    /// The session ended: nothing waits, and no cap fires against its surfaces or the next connection's.
    func endClearWakes() {
        clearWakeHolds.removeAll()
        clearChangeGate.forget()
        clearSyncHold.forget()
        for item in clearWakeTimers.values { item.cancel() }
        clearWakeTimers.removeAll()
    }

    /// The lines that open a synchronized update in each of `panes` the chunk about to be fed clears and holds
    /// (`TmuxClearSyncHold`): fed before the chunk, so only when it starts a line. One that doesn't leaves the pane
    /// to the program's own update, held open from here, and to the wake hold.
    func openClearSyncHolds(_ panes: [TmuxPaneID], startsLine: Bool) -> Data {
        let held = clearSyncHold.heldPanes
        let opened = panes.filter { held.contains($0) }
        guard !opened.isEmpty else { return Data() }
        guard startsLine else {
            for paneID in opened {
                VoiceMuxLog.debug(.terminal, "pane.clearSyncOpenMidLine", ["pane": paneID.rawValue])
            }
            return Data()
        }
        return Data(opened.map { "%output %\($0.rawValue) " + #"\033[?2026h"# + "\n" }.joined().utf8)
    }

    /// `paneID`'s clear hold ended: its synchronized update ends too, unless its program is inside one of its own.
    /// Main hears of the end as of the program's only when the program ended its update under the hold: a hold over a
    /// reprint that waits for its update's end (`GhosttyRedrawSettle`'s `synced`) would end at the controller's.
    private func endClearSyncHold(of paneID: TmuxPaneID) {
        guard let program = clearSyncHold.release(paneID), program != .open, let client, !shuttingDown else { return }
        let endedAt = ContinuousClock.now
        let result = ghostty_tmux_client_end_render_hold(client, paneID.rawValue)
        guard result == GHOSTTY_TMUX_RESULT_OK else {
            VoiceMuxLog.warning(
                .terminal, "pane.clearSyncEndFailed", ["pane": paneID.rawValue, "result": result.rawValue]
            )
            return
        }
        // Timed no more: the change the end reports doesn't end it a second time.
        renderHolds.removeValue(forKey: paneID)
        DispatchQueue.main.async {
            if program == .ended { self.callbacks.onPaneRenderHoldEnded(paneID, endedAt) }
            self.callbacks.onPaneSynchronizedUpdate(paneID, false)
        }
        paneTerminalChanged(paneID)
    }
}
