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
