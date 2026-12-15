import Foundation

/// Tries a server that couldn't be reached again while its session is on screen: 2, 5, 10 and 20 s after each
/// try that failed, then every 30 s (`delay(afterFailures:)`). The root model counts each failure of the session
/// on screen (`failed(_:)`) and stops the timer when the app goes to the background, the screen is left, or the
/// session connects or fails another way (`stop`). One session is timed at a time: the one on screen.
@MainActor
final class UnreachableRetryTimer {
    private static let delays: [Duration] = [.seconds(2), .seconds(5), .seconds(10), .seconds(20)]
    private static let steadyDelay: Duration = .seconds(30)

    /// The wait after the `failures`th failure in a row, counted from 1.
    static func delay(afterFailures failures: Int) -> Duration {
        let index = failures - 1
        return delays.indices.contains(index) ? delays[index] : steadyDelay
    }

    private let clock: any Clock<Duration>
    private let retry: @MainActor (SavedWorkspace.ID) -> Void
    private var failures = 0
    private var wait: Task<Void, Never>?

    init(clock: any Clock<Duration> = ContinuousClock(), retry: @escaping @MainActor (SavedWorkspace.ID) -> Void) {
        self.clock = clock
        self.retry = retry
    }

    /// The session whose failures are counted, until a stop.
    private(set) var workspaceID: SavedWorkspace.ID?
    var isWaiting: Bool { wait != nil }

    /// The session `id` failed to reach its server again: it's tried after the next delay. Another session's
    /// failure starts its own count.
    func failed(_ id: SavedWorkspace.ID) {
        if workspaceID != id { stop() }
        workspaceID = id
        failures += 1
        let delay = Self.delay(afterFailures: failures)
        wait?.cancel()
        wait = Task { [weak self, clock] in
            do { try await clock.sleep(for: delay) } catch { return }
            guard let self, !Task.isCancelled, self.workspaceID == id else { return }
            self.wait = nil
            self.retry(id)
        }
    }

    /// Ends any wait and the count.
    func stop() {
        wait?.cancel()
        wait = nil
        workspaceID = nil
        failures = 0
    }

    /// Ends the wait and the count if they're session `id`'s.
    func stop(_ id: SavedWorkspace.ID) {
        guard workspaceID == id else { return }
        stop()
    }
}
