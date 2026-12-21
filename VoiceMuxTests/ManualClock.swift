import Foundation
import Synchronization

/// A clock that moves only when a test moves it, for code that times itself on a `Clock`. A wait on it
/// checks the time each millisecond, so it ends soon after the test moves the clock past its deadline,
/// and ends at once when cancelled.
final class ManualClock: Clock {
    private let current: Mutex<ContinuousClock.Instant>
    private let sleepers = Mutex((pending: 0, started: 0))

    init(now: ContinuousClock.Instant = .now) {
        current = Mutex(now)
    }

    var now: ContinuousClock.Instant {
        current.withLock { $0 }
    }

    var minimumResolution: Duration { .zero }

    func advance(by duration: Duration) {
        current.withLock { $0 += duration }
    }

    /// How many waits are in progress right now, and how many have ever started. A test that advances the
    /// clock waits on these first, so the advance cannot land before the code under test starts waiting.
    var pendingSleepers: Int { sleepers.withLock { $0.pending } }
    var startedSleeps: Int { sleepers.withLock { $0.started } }

    /// Returns once exactly `count` waits are in progress. Waits for real time only while it is not so.
    func waitForPendingSleepers(_ count: Int, timeout: Duration = .seconds(10)) async -> Bool {
        let limit = ContinuousClock.now + timeout
        while pendingSleepers != count, ContinuousClock.now < limit {
            try? await Task.sleep(for: .milliseconds(1))
        }
        return pendingSleepers == count
    }

    /// Returns once `count` waits have ever started. A wait that was cancelled before it began still starts (and
    /// ends at once), so a test that made `count` of them knows they have all started, not which is still waiting:
    /// it then waits for the number in progress.
    func waitForStartedSleeps(_ count: Int, timeout: Duration = .seconds(10)) async -> Bool {
        let limit = ContinuousClock.now + timeout
        while startedSleeps < count, ContinuousClock.now < limit {
            try? await Task.sleep(for: .milliseconds(1))
        }
        return startedSleeps >= count
    }

    func sleep(until deadline: ContinuousClock.Instant, tolerance: Duration? = nil) async throws {
        sleepers.withLock { $0.pending += 1; $0.started += 1 }
        defer { sleepers.withLock { $0.pending -= 1 } }
        while now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
    }
}
