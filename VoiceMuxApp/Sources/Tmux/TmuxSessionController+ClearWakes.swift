import Foundation

extension TmuxSessionController {
    static let clearWakeCap = DispatchTimeInterval.nanoseconds(Int(TmuxClearWakeHolds.cap / .nanoseconds(1)))

    /// The chunk about to be fed clears these panes' screens and history: their renderer wakes wait until main has
    /// heard of the clear (`clearHeard`), `TmuxClearWakeHolds.cap` at most, so main holds the frame they show first.
    func holdWakes(afterClearing panes: [TmuxPaneID]) {
        let now = ContinuousClock.now
        for paneID in panes where surfacesByPaneID[paneID] != nil {
            guard let generation = clearWakeHolds.begin(paneID, at: now) else { continue }
            let item = DispatchWorkItem { [weak self] in self?.capClearWake(of: paneID, generation: generation) }
            clearWakeTimers.updateValue(item, forKey: paneID)?.cancel()
            queue.asyncAfter(deadline: .now() + Self.clearWakeCap, execute: item)
        }
    }

    /// Main heard of `paneID`'s clear and held what it shows: its renderer may draw.
    func clearHeard(_ paneID: TmuxPaneID) {
        queue.async { [self] in
            guard let released = clearWakeHolds.heard(paneID, at: .now) else { return }
            clearWakeTimers.removeValue(forKey: paneID)?.cancel()
            if released.wake { redrawPane(paneID) }
        }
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
    }

    /// `paneID` went: nothing waits for it, and its cap doesn't fire.
    func forgetClearWake(of paneID: TmuxPaneID) {
        clearWakeHolds.forget(paneID)
        clearWakeTimers.removeValue(forKey: paneID)?.cancel()
    }

    /// The session ended: nothing waits, and no cap fires against its surfaces or the next connection's.
    func endClearWakes() {
        clearWakeHolds.removeAll()
        for item in clearWakeTimers.values { item.cancel() }
        clearWakeTimers.removeAll()
    }
}
