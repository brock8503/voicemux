import Foundation

/// The debug channel to a tmux server: a test build's log, and a screenshot when the server asks, sent to the server
/// the app is connected to while that server's "Share debug info with this server" switch is on. Debug and
/// TestFlight builds only, never the App Store (`FeedbackReportAvailability`).
enum DebugShare {
    /// Whether this build may share at all, and so whether Settings shows the switch.
    static func isAvailable() -> Bool {
        FeedbackReportAvailability.current
    }

    /// Whether a new session with `server` shares: the server's switch, or on in a simulator build, except under the
    /// UI tests' simulated tmux, where it stays off unless a test turns the switch on.
    static func defaultForNewSession(server: SavedServer, isSimulatedTransport: Bool) -> Bool {
        if server.sharesDebugInfo { return true }
        #if targetEnvironment(simulator)
        return !isSimulatedTransport
        #else
        return false
        #endif
    }
}

/// Every line the app's log writes to its own file, handed on as written, without its newline, on the log's queue,
/// to whoever subscribed: the debug channel. Nothing is logged for it; with no subscribers a line costs a lock check.
final class VoiceMuxLogFeed: @unchecked Sendable {
    static let shared = VoiceMuxLogFeed()

    private let lock = NSLock()
    private var sinks: [UUID: @Sendable (String) -> Void] = [:]

    func subscribe(_ sink: @escaping @Sendable (String) -> Void) -> UUID {
        let id = UUID()
        lock.withLock { sinks[id] = sink }
        return id
    }

    func unsubscribe(_ id: UUID) {
        lock.withLock { sinks[id] = nil }
    }

    func deliver(_ line: String) {
        let current = lock.withLock { sinks.isEmpty ? [] : Array(sinks.values) }
        for sink in current { sink(line) }
    }
}
