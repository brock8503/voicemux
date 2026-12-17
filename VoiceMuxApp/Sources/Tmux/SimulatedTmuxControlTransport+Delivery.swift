#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// How the simulated transport delivers what its server prints: over the simulated link, held while a pane is paused.
extension SimulatedTmuxControlTransport {
    /// Sends `text` over the link: at once without a `network`, else after its delay, never before what was sent
    /// before it, and with whatever else has arrived by then in one read.
    func yield(_ text: String) {
        let text = server.clientPausedPanes.isEmpty ? text : droppingClientPausedOutput(text)
        guard !text.isEmpty else { return }
        guard var link = network else {
            continuation.yield(Data(text.utf8))
            return
        }
        let now = ContinuousClock.now
        let arrives: ContinuousClock.Instant
        if let last = lastArrival, last > now, link.joinsBurst() {
            arrives = last
        } else {
            arrives = max(lastArrival ?? now, now + link.delay())
        }
        network = link
        lastArrival = arrives
        inFlight.append((arrives, text))
        scheduleDelivery()
    }

    private func scheduleDelivery() {
        guard !deliveryScheduled, let first = inFlight.first else { return }
        deliveryScheduled = true
        Task {
            try? await Task.sleep(until: first.arrives, clock: .continuous)
            self.deliver()
        }
    }

    /// Everything that has arrived, in one read.
    private func deliver() {
        deliveryScheduled = false
        let now = ContinuousClock.now
        let arrived = inFlight.prefix { $0.arrives <= now }
        inFlight.removeFirst(arrived.count)
        if !arrived.isEmpty { continuation.yield(Data(arrived.map(\.text).joined().utf8)) }
        if server.exited, inFlight.isEmpty { continuation.finish() }
        scheduleDelivery()
    }

    /// Closes the link once what is on it has arrived, as tmux closes a client it told `%exit`.
    func finishOnceDelivered() {
        finished = true
        if inFlight.isEmpty { continuation.finish() }
    }

    /// The busy pane's output, unless tmux has paused it: then it goes nowhere, as tmux drops it, and the client's
    /// recapture finds what it printed.
    func yieldUnlessPaused(_ text: String) {
        guard !pausedPanes.contains(server.busyPane) else { return }
        yield(text)
    }

    /// tmux pauses the busy pane (`Redraw.pauseEvery`) until the client recaptures it, or for at most
    /// `pauseLimit`.
    func pauseBusyPane() {
        let pane = server.busyPane
        guard pausedPanes.insert(pane).inserted else { return }
        yield("%pause %\(pane)\n")
        Task {
            try? await Task.sleep(for: Self.pauseLimit)
            self.pausedPanes.remove(pane)
        }
    }

    /// The longest a pause lasts without a recapture.
    static let pauseLimit: Duration = .seconds(2)
}
#endif
