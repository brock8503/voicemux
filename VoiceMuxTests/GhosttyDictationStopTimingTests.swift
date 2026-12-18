import XCTest
@testable import VoiceMux

/// What Nano's Stop costs, split into the wait for the pass in flight and the microphone, then the final pass.
final class GhosttyDictationStopTimingTests: XCTestCase {
    func testStopSplitsIntoTheWaitAndTheFinalPass() {
        let stopped = ContinuousClock.now
        let timing = GhosttyDictationStopTiming(
            stopped: stopped, waited: stopped + .milliseconds(340), finished: stopped + .milliseconds(1_215)
        )
        XCTAssertEqual(timing.waitMs, 340)
        XCTAssertEqual(timing.transcribeMs, 875)
        XCTAssertEqual(timing.stopToFinalMs, 1_215)
    }

    func testAClockThatSeemsToRunBackwardsNeverLogsANegativeTime() {
        let stopped = ContinuousClock.now
        let timing = GhosttyDictationStopTiming(
            stopped: stopped, waited: stopped + .milliseconds(50), finished: stopped + .milliseconds(20)
        )
        XCTAssertEqual(timing.waitMs, 50)
        XCTAssertEqual(timing.transcribeMs, 0)
        XCTAssertEqual(timing.stopToFinalMs, 50)
    }
}
