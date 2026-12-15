import Foundation

/// A clock whose waits end only when cancelled: a test's root model never tries an unreachable server by itself, so
/// a try can't land in a later test's session. Its waits hold no timer that polls.
struct StoppedClock: Clock {
    var now: ContinuousClock.Instant { .now }
    var minimumResolution: Duration { .zero }

    func sleep(until deadline: ContinuousClock.Instant, tolerance: Duration? = nil) async throws {
        while true { try await Task.sleep(for: .seconds(3_600)) }
    }
}
