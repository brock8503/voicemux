import Synchronization
import XCTest
@testable import VoiceMux

final class VoiceMuxSSHKeepaliveTests: XCTestCase {
    func testNoProbeWhileTrafficArrives() {
        let now = ContinuousClock.now
        XCTAssertFalse(VoiceMuxSSHKeepalive.shouldProbe(lastInbound: now - .seconds(3), now: now))
    }

    func testProbeAfterIdleInterval() {
        let now = ContinuousClock.now
        XCTAssertTrue(VoiceMuxSSHKeepalive.shouldProbe(lastInbound: now - .seconds(11), now: now))
    }

    func testDeadAfterUnansweredProbe() async throws {
        let clock = ManualClock()
        let start = clock.now
        let root = FakeKeepaliveRoot(clock: clock, answersProbes: false)
        let keepalive = Task { await VoiceMuxSSHKeepalive.run(on: root, clock: clock) }

        // Quiet for just under the idle interval: no probe yet.
        try await settle()
        clock.advance(by: .seconds(9))
        try await settle()
        XCTAssertEqual(root.probeCount, 0)

        // The idle interval passes: one probe, which goes unanswered.
        clock.advance(by: .seconds(1))
        try await waitUntil { root.probeCount == 1 }
        XCTAssertTrue(root.isOpen)

        // The probe's deadline passes: the connection is closed as dead, about 20 s after it went quiet.
        clock.advance(by: .seconds(10))
        try await waitUntil { !root.isOpen }
        let closedAt = try XCTUnwrap(root.closedAt)
        XCTAssertEqual(closedAt - start, .seconds(20))
        _ = await keepalive.value
    }

    /// Bytes arrive partway through a wait: the probe comes 10 s after them, not at the next whole interval, so
    /// the connection is closed about 20 s after it went silent.
    func testDeadAboutTwentySecondsAfterLastInbound() async throws {
        let clock = ManualClock()
        let root = FakeKeepaliveRoot(clock: clock, answersProbes: false)
        let keepalive = Task { await VoiceMuxSSHKeepalive.run(on: root, clock: clock) }

        try await settle()
        clock.advance(by: .seconds(1))
        root.receive()
        let lastInbound = clock.now
        for _ in 0..<30 where root.isOpen {
            try await settle()
            clock.advance(by: .seconds(1))
        }
        try await waitUntil { !root.isOpen }
        let closedAt = try XCTUnwrap(root.closedAt)
        XCTAssertLessThanOrEqual(closedAt - lastInbound, .seconds(21))
        XCTAssertEqual(root.probeCount, 1)
        _ = await keepalive.value
    }

    /// A pooled connection with no leases carries nothing to keep alive: it isn't probed while it waits to close
    /// idle, however quiet. Leased again, it is.
    func testAConnectionNothingLeasesIsNotProbed() async throws {
        let clock = ManualClock()
        let root = FakeKeepaliveRoot(clock: clock, answersProbes: true)
        root.isInUse = false
        let keepalive = Task { await VoiceMuxSSHKeepalive.run(on: root, clock: clock) }

        for _ in 0..<6 {
            try await settle()
            clock.advance(by: .seconds(10))
        }
        try await settle()
        XCTAssertEqual(root.probeCount, 0)
        XCTAssertTrue(root.isOpen)

        root.isInUse = true
        clock.advance(by: .seconds(1))
        try await waitUntil { root.probeCount == 1 }

        keepalive.cancel()
        _ = await keepalive.value
    }

    /// A connection serving only sessions in the background is probed after 45 s of quiet, not 10.
    func testABackgroundConnectionIsProbedAfterTheLongerInterval() async throws {
        let clock = ManualClock()
        let root = FakeKeepaliveRoot(clock: clock, answersProbes: true)
        root.idleInterval = VoiceMuxSSHKeepalive.backgroundIdleInterval
        let keepalive = Task { await VoiceMuxSSHKeepalive.run(on: root, clock: clock) }

        for _ in 0..<44 {
            try await settle()
            clock.advance(by: .seconds(1))
        }
        try await settle()
        XCTAssertEqual(root.probeCount, 0, "probed a background connection before 45 s")
        clock.advance(by: .seconds(1))
        try await waitUntil { root.probeCount == 1 }

        keepalive.cancel()
        _ = await keepalive.value
    }

    /// A session shown again: its connection, quiet for longer than the shown interval, is probed at once rather
    /// than a wait later, so a link that died while it was in the background shows within seconds of the switch.
    func testAConnectionShownAgainAfterItsIntervalIsProbedAtOnce() async throws {
        let clock = ManualClock()
        let root = FakeKeepaliveRoot(clock: clock, answersProbes: true)
        clock.advance(by: .seconds(30))
        let keepalive = Task { await VoiceMuxSSHKeepalive.run(on: root, clock: clock, probeAtOnce: true) }
        try await waitUntil { root.probeCount == 1 }
        keepalive.cancel()
        _ = await keepalive.value

        // Quiet for less than the interval: nothing to check yet.
        root.receive()
        clock.advance(by: .seconds(5))
        let quiet = Task { await VoiceMuxSSHKeepalive.run(on: root, clock: clock, probeAtOnce: true) }
        try await settle()
        XCTAssertEqual(root.probeCount, 1)
        quiet.cancel()
        _ = await quiet.value
    }

    func testResumeAfterSuspendProbesOnce() async throws {
        let clock = ManualClock()
        let root = FakeKeepaliveRoot(clock: clock, answersProbes: true)
        let keepalive = Task { await VoiceMuxSSHKeepalive.run(on: root, clock: clock) }

        try await settle()
        clock.advance(by: .seconds(300))
        try await waitUntil { root.probeCount >= 1 }
        try await settle()
        XCTAssertEqual(root.probeCount, 1)

        keepalive.cancel()
        _ = await keepalive.value
    }

    func testKeepaliveStopsOnClose() async throws {
        let clock = ManualClock()
        let root = FakeKeepaliveRoot(clock: clock, answersProbes: true)
        let keepalive = Task { await VoiceMuxSSHKeepalive.run(on: root, clock: clock) }

        try await settle()
        root.close()
        clock.advance(by: .seconds(60))
        _ = await keepalive.value
        XCTAssertEqual(root.probeCount, 0)
    }

    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(50))
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("condition not met in time")
    }
}

/// A connection on a manual clock. A probe it answers proves it alive (and counts as bytes heard); one it doesn't
/// answer closes it once `channelOpenDeadline` passes, like `VoiceMuxSSHRoot.checkAlive`.
private final class FakeKeepaliveRoot: VoiceMuxSSHKeepaliveTarget, @unchecked Sendable {
    private struct State {
        var lastInbound: ContinuousClock.Instant
        var isOpen = true
        var probeCount = 0
        var closedAt: ContinuousClock.Instant?
        var isInUse = true
        var idleInterval = VoiceMuxSSHKeepalive.shownIdleInterval
    }

    private let clock: ManualClock
    private let answersProbes: Bool
    private let state: Mutex<State>

    init(clock: ManualClock, answersProbes: Bool) {
        self.clock = clock
        self.answersProbes = answersProbes
        state = Mutex(State(lastInbound: clock.now))
    }

    var isOpen: Bool { state.withLock { $0.isOpen } }
    var isInUse: Bool {
        get { state.withLock { $0.isInUse } }
        set { state.withLock { $0.isInUse = newValue } }
    }
    var idleInterval: Duration {
        get { state.withLock { $0.idleInterval } }
        set { state.withLock { $0.idleInterval = newValue } }
    }
    var probeCount: Int { state.withLock { $0.probeCount } }
    var closedAt: ContinuousClock.Instant? { state.withLock { $0.closedAt } }

    var timeSinceInbound: Duration {
        let now = clock.now
        return state.withLock { now - $0.lastInbound }
    }

    func receive() {
        let now = clock.now
        state.withLock { $0.lastInbound = now }
    }

    func close() {
        let now = clock.now
        state.withLock {
            $0.isOpen = false
            $0.closedAt = $0.closedAt ?? now
        }
    }

    func probeForKeepalive() async {
        state.withLock { $0.probeCount += 1 }
        if answersProbes {
            let now = clock.now
            state.withLock { $0.lastInbound = now }
            return
        }
        let deadline = clock.now + .nanoseconds(VoiceMuxSSHRoot.channelOpenDeadline.nanoseconds)
        try? await clock.sleep(until: deadline)
        close()
    }
}

/// A connection's liveness probe runs once at a time: a check asked for while one is under way joins it instead of
/// opening another channel behind it, and the next check after it ends runs again.
final class VoiceMuxSingleFlightTests: XCTestCase {
    func testACallWhileOneRunsDoesNotRunAgain() async {
        let flight = VoiceMuxSingleFlight()
        let runs = Mutex(0)
        let (started, startedContinuation) = AsyncStream<Void>.makeStream()
        let (release, releaseContinuation) = AsyncStream<Void>.makeStream()
        let first = Task {
            await flight.run {
                runs.withLock { $0 += 1 }
                startedContinuation.yield()
                for await _ in release { break }
            }
        }
        for await _ in started { break }

        let joined = await flight.run { runs.withLock { $0 += 1 } }
        XCTAssertFalse(joined, "a second probe ran while the first was under way")
        releaseContinuation.yield()
        let firstRan = await first.value
        XCTAssertTrue(firstRan)

        let again = await flight.run { runs.withLock { $0 += 1 } }
        XCTAssertTrue(again, "the next probe after the first ended didn't run")
        XCTAssertEqual(runs.withLock { $0 }, 2)
    }
}

/// A server a prewarm couldn't reach is left alone for a minute, then longer after each failure, up to half an
/// hour; reaching it starts over.
final class VoiceMuxPrewarmBackoffTests: XCTestCase {
    func testAFailedPrewarmWaitsLongerEachTimeUpToHalfAnHour() {
        let start = ContinuousClock.now
        var backoff = VoiceMuxPrewarmBackoff<String>()
        XCTAssertTrue(backoff.allows("down", at: start))

        XCTAssertEqual(backoff.failed("down", at: start), .seconds(60))
        XCTAssertFalse(backoff.allows("down", at: start + .seconds(59)))
        XCTAssertTrue(backoff.allows("down", at: start + .seconds(60)))
        XCTAssertTrue(backoff.allows("up", at: start), "another server is held back")

        XCTAssertEqual(backoff.failed("down", at: start + .seconds(60)), .seconds(120))
        XCTAssertFalse(backoff.allows("down", at: start + .seconds(179)))
        XCTAssertEqual(
            (3...12).map { VoiceMuxPrewarmBackoff<String>.wait(afterFailures: $0) },
            [240, 480, 960, 1800, 1800, 1800, 1800, 1800, 1800, 1800].map { .seconds($0) }
        )
    }

    func testReachingTheServerStartsOver() {
        let start = ContinuousClock.now
        var backoff = VoiceMuxPrewarmBackoff<String>()
        backoff.failed("down", at: start)
        backoff.failed("down", at: start + .seconds(60))
        backoff.succeeded("down")
        XCTAssertTrue(backoff.allows("down", at: start + .seconds(61)))
        XCTAssertEqual(backoff.failed("down", at: start + .seconds(61)), .seconds(60))
    }
}
