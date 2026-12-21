#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// The simulated transport's attach: the greeting, then what its server is set to do later, on a first connection or a
// reconnect.
extension SimulatedTmuxControlTransport {
    func start(initialViewport: TmuxControlViewport?) async throws {
        guard !started else { return }
        started = true
        let connection = await connect()
        historyGeneration = connection.generation
        if Self.dropsFirstReconnect, Self.history.takeReconnectDrop(connection.generation) {
            continuation.yield(Data(server.greeting.utf8))
            drop()
            return
        }
        if connection.number > 1 { attachAtAnotherClientsWidth() }
        continuation.yield(Data(server.greeting.utf8))
        if connection.number > 1 {
            disturbAfterReconnect()
        } else {
            scheduleFirstConnectionEvents()
        }
        scheduleTimedRedraws()
        scheduleLateClientSize()
        printThePanesLines(unlessPrinted: connection.hasPrinted)
    }

    /// This connection's number, whether the panes printed in an earlier one and the history's generation, all read
    /// before a reconnect's wait. Only a server set to drop its connection is reconnected to; any other is new each
    /// time, as when every test starts its own.
    private func connect() async -> Connection {
        let isReconnectable = server.dropAfter != nil || server.abortAfter != nil
        let connection = isReconnectable
            ? Self.history.connect() : Connection(number: 1, hasPrinted: false, generation: Self.history.generation)
        // A reconnect finds the panes holding what they printed before, and reads it with capture-pane.
        server.hasPrinted = connection.hasPrinted
        if connection.number > 1 {
            // A reconnect takes a moment, as over a network, and finds what the panes printed while it was away.
            server.scrollbackLines += server.linesPrintedWhileAway
            try? await Task.sleep(for: .seconds(3))
        }
        return connection
    }

    /// With `reconnectColumns`: another client owns the window's size when this one comes back, so it attaches at
    /// that width. The size this client sends is held a moment, then taken, as tmux does once this client is the
    /// latest.
    private func attachAtAnotherClientsWidth() {
        guard let wide = server.reconnectColumns else { return }
        server.columns = wide
        server.clientSizeHold = .whole
        Task {
            try? await Task.sleep(for: self.server.reconnectSizeReturn)
            self.takeClientSize()
        }
    }

    /// With `disturbsAfterReconnect`, as the window goes back to this client's size: tmux pauses a pane that fell
    /// behind, which the client recaptures, and the pane's program redraws its last lines (erasing and printing them
    /// again, as Ink does), a few times over the next moments.
    private func disturbAfterReconnect() {
        if server.historyComesLate {
            server.isHistoryShort = true
        }
        guard server.disturbsAfterReconnect else { return }
        let disturbances = server.disturbancesAfterReconnect
        let lateBy: Duration = server.historyComesLate ? .seconds(3) : .zero
        Task {
            // Late history comes a while after the new screen first draws, as from a slow server.
            try? await Task.sleep(for: lateBy)
            for (delay, text) in disturbances {
                try? await Task.sleep(for: delay)
                // The whole history is there by the recapture the first pause makes.
                self.completeHistory()
                self.yield(text)
            }
        }
    }

    /// What only a first connection does later: drop (`dropAfter`), hear of a session made elsewhere (`lateSession`)
    /// and receive a line that isn't control mode (`abortAfter`).
    private func scheduleFirstConnectionEvents() {
        if let dropAfter = server.dropAfter {
            scheduledDrop = Task {
                try? await Task.sleep(for: dropAfter)
                guard !Task.isCancelled else { return }
                self.drop()
            }
        }
        if let late = server.lateSession {
            Task {
                try? await Task.sleep(for: late.after)
                guard !self.finished, self.isCurrent else { return }
                SimulatedSessionChanges.shared.make(late.name)
                // As tmux 3.8 tells a control client of a session made elsewhere: its new window, unlinked from this
                // client's session, then that the sessions changed.
                self.yield("%unlinked-window-add @\(Self.lateSessionWindowID)\n%sessions-changed\n")
            }
        }
        if let abortAfter = server.abortAfter {
            Task {
                try? await Task.sleep(for: abortAfter)
                guard !self.finished else { return }
                self.yield(Self.protocolViolation)
            }
        }
    }

    private func scheduleLateClientSize() {
        guard let late = server.lateClientSize else { return }
        Task {
            try? await Task.sleep(for: late)
            guard !self.finished else { return }
            self.takeClientSize()
        }
    }

    /// Output tmux would send once the panes are on screen; sent late, as a shell's would be, so the client has a
    /// terminal for each pane by then. Only the first connection's panes print it.
    private func printThePanesLines(unlessPrinted hasPrinted: Bool) {
        guard !server.scrollbackOutput.isEmpty, !hasPrinted else {
            startLiveRedraws()
            return
        }
        Task {
            try? await Task.sleep(for: .seconds(2))
            // A test that ended meanwhile reset the history: the next test's connection is a first one again.
            guard self.isCurrent else { return }
            // Made now, at the size the client has sent by then, which a path wrapped to the width needs.
            self.yield(self.server.scrollbackOutput)
            Self.history.markPrinted(self.historyGeneration)
            // From now on the panes hold what they printed, as tmux's do: a recapture in this connection (after a
            // resize on the alternate screen, say) reads it back rather than finding the panes empty.
            self.server.hasPrinted = true
            self.startLiveRedraws()
        }
    }

    /// The connection goes, as a network drop does: the stream ends with an error and tmux keeps running. A drop
    /// scheduled before the history was reset still ends its own connection but leaves the new history alone.
    private func drop() {
        Self.history.markDropped(historyGeneration)
        finished = true
        continuation.finish(throwing: SimulatedDrop())
    }

    /// A line no tmux sends: control mode puts everything in a notification or a block.
    static let protocolViolation = "not control mode\n"

    private struct SimulatedDrop: LocalizedError {
        var errorDescription: String? { "The simulated connection dropped." }
    }

    /// What the simulated tmux server has done across this process's connections to it.
    private static let history = ConnectionHistory()

    /// Forgets every earlier connection, so the next one is a first connection again: in-process tests launch the
    /// app many times in one process (`TestReset`).
    static func resetForInProcessTests() {
        history.reset()
    }

    /// The connections made since the last reset, as `connect()` numbered them, and whether one of them printed
    /// the panes' lines or dropped.
    static var connectionHistory: HistorySnapshot { history.snapshot }

    struct Connection {
        let number: Int
        let hasPrinted: Bool
        let generation: Int
    }

    struct HistorySnapshot {
        let count: Int
        let printed: Bool
        let dropped: Bool
    }

    /// Whether the history is still the one this connection was made in: no in-process launch reset it since.
    var isCurrent: Bool { Self.history.generation == historyGeneration }

    /// With `VOICEMUX_UI_TEST_TMUX_DROP_RECONNECT=1`, the first reconnect drops too, just after tmux's greeting and
    /// before its screen draws: a link that fails again while the reconnect is still loading.
    /// Read at each connection, not once a process, so each in-process launch has its own.
    private static var dropsFirstReconnect: Bool {
        VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_TMUX_DROP_RECONNECT"] == "1"
    }
    /// The late session's window, numbered past any a test describes.
    private static let lateSessionWindowID = 900

    private final class ConnectionHistory: @unchecked Sendable {
        private let lock = NSLock()
        private var connections = 0
        private var printed = false
        private var dropped = false
        private var reconnectDropped = false
        /// Counts resets, so a mark scheduled before one is ignored.
        private var resets = 0

        var generation: Int { lock.withLock { resets } }
        var snapshot: HistorySnapshot {
            lock.withLock { HistorySnapshot(count: connections, printed: printed, dropped: dropped) }
        }

        func connect() -> Connection {
            lock.withLock {
                connections += 1
                return Connection(number: connections, hasPrinted: printed, generation: resets)
            }
        }

        func markPrinted(_ generation: Int) {
            lock.withLock { if generation == resets { printed = true } }
        }

        /// Ignored once the history was reset after `generation`.
        func markDropped(_ generation: Int) {
            lock.withLock { if generation == resets { dropped = true } }
        }

        func reset() {
            lock.withLock {
                connections = 0
                printed = false
                dropped = false
                reconnectDropped = false
                resets += 1
            }
        }

        /// True once: for the first connection after a drop.
        func takeReconnectDrop(_ generation: Int) -> Bool {
            lock.withLock {
                guard generation == resets, dropped, !reconnectDropped else { return false }
                reconnectDropped = true
                return true
            }
        }
    }

    /// Late history is all there now (`SimulatedTmuxServer.historyComesLate`).
    private func completeHistory() {
        server.isHistoryShort = false
    }
}
#endif
