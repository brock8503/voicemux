import Foundation

/// An answered claim or switch waits for the layout it should bring before the next one goes, so neither acts on a
/// stale topology. Another client can take the size back first, or tmux may change nothing, and then no layout
/// comes: past `topologyWait` the wait ends, and the next tap, key or switch goes.
extension TmuxSessionController {
    /// Whether the answered claim still waits for its layout. Past the wait it gives up, so a tap, a key or a return
    /// to the app claims the size again while another client holds it.
    func viewportClaimStillAwaitsTopology() -> Bool {
        preconditionOnWriterQueue()
        guard viewportClaimAwaitingTopology else { return false }
        guard let since = viewportClaimAwaitingSince, DispatchTime.now() >= since + topologyWait else { return true }
        viewportClaimAwaitingTopology = false
        viewportClaimAwaitingSince = nil
        VoiceMuxLog.info(.tmux, "viewportClaim.layoutMissed")
        return false
    }

    /// Lifts the answered switch's barrier if no layout has by the end of the wait, and sends the switch it held.
    func waitForMutationLayout() {
        preconditionOnWriterQueue()
        mutationBarrierWaits &+= 1
        let wait = mutationBarrierWaits
        queue.asyncAfter(deadline: .now() + topologyWait) { [weak self] in
            guard let self, mutationBarrierWaits == wait, successfulMutationRequiredAfterRevision != nil else { return }
            successfulMutationRequiredAfterRevision = nil
            VoiceMuxLog.info(.tmux, "navigation.layoutMissed", ["held": deferredNavigationIntent != nil])
            guard deferredNavigationIntent != nil else { return }
            admitDeferredMutationsIfPossible()
            _ = drainOutbound()
        }
    }
}
