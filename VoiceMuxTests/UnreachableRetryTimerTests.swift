import XCTest
@testable import VoiceMux

/// The retries after a server couldn't be reached: 2, 5, 10 and 20 s after each failure, then every 30 s, and
/// none once stopped.
@MainActor
final class UnreachableRetryTimerTests: XCTestCase {
    private let id = SavedWorkspace.ID()
    private var clock: ManualClock!
    private var retried: [SavedWorkspace.ID] = []
    private var timer: UnreachableRetryTimer!

    override func setUp() async throws {
        clock = ManualClock()
        retried = []
        timer = UnreachableRetryTimer(clock: clock) { [unowned self] in retried.append($0) }
    }

    func testTheDelaysBackOffThenHoldAtThirtySeconds() {
        let delays = (1...7).map(UnreachableRetryTimer.delay(afterFailures:))
        XCTAssertEqual(delays, [2, 5, 10, 20, 30, 30, 30].map { Duration.seconds($0) })
    }

    func testEachFailureRetriesAfterItsDelay() async {
        for (failure, seconds) in [2, 5, 10, 20, 30, 30].enumerated() {
            timer.failed(id)
            let started = await clock.waitForPendingSleepers(1)
            XCTAssertTrue(started, "failure \(failure + 1) didn't wait")
            clock.advance(by: .seconds(seconds) - .milliseconds(1))
            await settle()
            XCTAssertEqual(retried.count, failure, "failure \(failure + 1) retried before \(seconds) s")
            clock.advance(by: .milliseconds(1))
            await waitForRetries(failure + 1)
            XCTAssertEqual(retried.count, failure + 1, "failure \(failure + 1) didn't retry at \(seconds) s")
        }
        XCTAssertEqual(Set(retried), [id])
    }

    func testStoppingDropsTheWaitAndStartsTheCountAgain() async {
        timer.failed(id)
        timer.failed(id)
        // As below: the first failure's cancelled wait still starts, so wait for both before reading the count.
        guard await clock.waitForStartedSleeps(2), await clock.waitForPendingSleepers(1) else {
            return XCTFail("the second failure didn't wait")
        }
        timer.stop()
        let ended = await clock.waitForPendingSleepers(0)
        XCTAssertTrue(ended, "the wait went on after stop")
        clock.advance(by: .seconds(60))
        await settle()
        XCTAssertEqual(retried, [], "a stopped timer retried")
        XCTAssertFalse(timer.isWaiting)

        timer.failed(id)
        guard await clock.waitForStartedSleeps(3), await clock.waitForPendingSleepers(1) else {
            return XCTFail("the failure after the stop didn't wait")
        }
        clock.advance(by: .seconds(2))
        await waitForRetries(1)
        XCTAssertEqual(retried, [id], "after a stop the first failure didn't wait 2 s again")
    }

    func testAnotherSessionStartsItsOwnCount() async {
        timer.failed(id)
        timer.failed(id)
        let other = SavedWorkspace.ID()
        timer.failed(other)
        XCTAssertEqual(timer.workspaceID, other)
        // Each failure starts a wait and cancels the one before. A cancelled wait still starts and ends at once, so
        // one wait in progress can be a cancelled one: advance only once all three have started and only the other
        // session's is left, or the advance lands before its wait begins and it never ends.
        guard await clock.waitForStartedSleeps(3) else { return XCTFail("the three failures didn't each start a wait") }
        guard await clock.waitForPendingSleepers(1) else { return XCTFail("the other session's failure didn't wait") }
        clock.advance(by: .seconds(2))
        await waitForRetries(1)
        XCTAssertEqual(retried, [other], "the other session's first failure didn't retry after 2 s alone")
    }

    func testStoppingOneSessionLeavesAnothersWait() async {
        timer.failed(id)
        timer.stop(SavedWorkspace.ID())
        XCTAssertTrue(timer.isWaiting, "stopping another session stopped this one's wait")
        timer.stop(id)
        XCTAssertFalse(timer.isWaiting)
    }

    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(20))
    }

    private func waitForRetries(_ count: Int) async {
        let limit = ContinuousClock.now + .seconds(5)
        while retried.count < count, ContinuousClock.now < limit {
            try? await Task.sleep(for: .milliseconds(2))
        }
    }
}
