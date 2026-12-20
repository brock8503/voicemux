import Foundation
import GhosttyKit
import OSLog

extension TmuxSessionController {
    /// A hold times out a fixed time after it begins; a hold seen to end needs nothing. True when the output ended a
    /// hold since the last report: one being timed that is no longer held or was followed by another, or one that
    /// began and ended between the two reports. A hold the timeout ended isn't timed any more, so the reset its
    /// program sends later ends nothing.
    func trackRenderHold(of paneID: TmuxPaneID, held: Bool, generation: UInt64) -> Bool {
        let last = renderHoldGenerations.updateValue(generation, forKey: paneID) ?? 0
        let began = generation &- last
        let ended = renderHolds[paneID] != nil ? (!held || began > 0) : (began > 0 && (!held || began > 1))
        guard held else {
            renderHolds.removeValue(forKey: paneID)
            return ended
        }
        guard renderHolds[paneID]?.generation != generation else { return ended }
        renderHolds[paneID] = RenderHold(generation: generation, began: .now, deadline: .now() + renderHoldTimeout)
        if renderHoldTimer == nil { scheduleRenderHoldTimer() }
        return ended
    }

    /// One timer for the earliest deadline. A hold that begins again only moves its own deadline, so a program that
    /// draws every frame inside a hold wakes this at most once per timeout.
    private func scheduleRenderHoldTimer() {
        guard let earliest = renderHolds.values.map(\.deadline).min() else {
            renderHoldTimer?.cancel()
            renderHoldTimer = nil
            return
        }
        let timer = renderHoldTimer ?? {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.setEventHandler { [weak self] in self?.endExpiredRenderHolds() }
            timer.activate()
            renderHoldTimer = timer
            return timer
        }()
        timer.schedule(deadline: earliest, leeway: .milliseconds(50))
    }

    private func endExpiredRenderHolds() {
        preconditionOnWriterQueue()
        guard let client, !shuttingDown else { return }
        let now = DispatchTime.now()
        let expired = renderHolds.filter { $0.value.deadline <= now }.map(\.key)
        for paneID in expired {
            guard let blockBegan = renderHolds.removeValue(forKey: paneID)?.began else { continue }
            let endedAt = ContinuousClock.now
            guard ghostty_tmux_client_end_render_hold(client, paneID.rawValue) == GHOSTTY_TMUX_RESULT_OK else {
                continue
            }
            // Main hears of it before the renderer is woken, so it takes the pane's frame before the half-drawn update.
            DispatchQueue.main.async {
                self.callbacks.onPaneRenderHoldTimedOut(paneID, endedAt, blockBegan)
                self.callbacks.onPaneSynchronizedUpdate(paneID, false)
            }
            paneTerminalChanged(paneID)
        }
        scheduleRenderHoldTimer()
    }

    func endRenderHoldTracking() {
        renderHolds.removeAll()
        renderHoldGenerations.removeAll()
        renderHoldTimer?.cancel()
        renderHoldTimer = nil
    }
}
