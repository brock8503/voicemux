import Foundation
import GhosttyKit
import OSLog

extension TmuxSessionController {
    /// Turns GhosttyKit's local echo prediction on or off. Off, no guesses are drawn.
    func setPredictsTyping(_ enabled: Bool) {
        queue.async { [self] in
            guard predictsTyping != enabled else { return }
            predictsTyping = enabled
            guard let client, !shuttingDown else { return }
            _ = ghostty_tmux_client_set_prediction(client, enabled)
            if !enabled {
                for paneID in stopPredictionExpiry() { redrawPane(paneID) }
            }
        }
    }

    func applyPrediction(to client: ghostty_tmux_client_t) {
        roundTripStarts.removeAll()
        _ = ghostty_tmux_client_set_prediction(client, predictsTyping)
        pushedRttMilliseconds = nil
        if let rtt = rttEstimator.medianMilliseconds,
           ghostty_tmux_client_set_rtt(client, rtt) == GHOSTTY_TMUX_RESULT_OK {
            pushedRttMilliseconds = rtt
        }
    }

    func recordRoundTrip(startedAt start: ContinuousClock.Instant) {
        rttEstimator.record(roundTripClock.now - start)
        guard let client, let rtt = rttEstimator.medianMilliseconds, rtt != pushedRttMilliseconds else { return }
        if ghostty_tmux_client_set_rtt(client, rtt) == GHOSTTY_TMUX_RESULT_OK {
            pushedRttMilliseconds = rtt
        }
    }

    /// A key was queued for `paneID`: GhosttyKit may have guessed its echo, so the pane is redrawn and the guesses
    /// expire on a timer, which drops them even when no output comes.
    func keySent(to paneID: TmuxPaneID) {
        let predicting = predictsTyping
            && (pushedRttMilliseconds ?? 0) >= TmuxPredictionExpiry.minimumRttMilliseconds
        guard predicting else { return }
        redrawPane(paneID)
        if predictionExpiry.keySent(to: paneID, predicting: true) { startPredictionExpiryTimer() }
    }

    private func startPredictionExpiryTimer() {
        guard predictionExpiryTimer == nil else { return }
        let interval = DispatchTimeInterval.milliseconds(
            Int(TmuxPredictionExpiry.interval / .milliseconds(1))
        )
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in self?.expirePredictions() }
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(10))
        timer.activate()
        predictionExpiryTimer = timer
    }

    private func expirePredictions() {
        preconditionOnWriterQueue()
        guard let client, !shuttingDown else {
            _ = stopPredictionExpiry()
            return
        }
        var changed = false
        var pending = false
        guard ghostty_tmux_client_expire_predictions(client, &changed, &pending) == GHOSTTY_TMUX_RESULT_OK else {
            _ = stopPredictionExpiry()
            return
        }
        for paneID in predictionExpiry.ticked(changed: changed, pending: pending) { redrawPane(paneID) }
        if !predictionExpiry.isRunning {
            predictionExpiryTimer?.cancel()
            predictionExpiryTimer = nil
        }
    }

    /// Stops the expiry timer and returns the panes that may still draw guesses.
    func stopPredictionExpiry() -> Set<TmuxPaneID> {
        predictionExpiryTimer?.cancel()
        predictionExpiryTimer = nil
        return predictionExpiry.stop()
    }
}
