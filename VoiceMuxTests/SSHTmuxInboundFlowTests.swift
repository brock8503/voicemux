import XCTest

@testable import VoiceMux

/// tmux's output is read off the SSH channel only while the app has fed what it read before: past a high-water
/// mark the reads stop, the channel's window fills, and tmux falls behind on its side, where its `pause-after`
/// pauses the pane instead of the app queueing its output without limit.
final class SSHTmuxInboundFlowTests: XCTestCase {
    private final class Reads: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var requested: Int { lock.withLock { count } }
        func request() { lock.withLock { count += 1 } }
    }

    func testStartingAsksForTheFirstRead() {
        let reads = Reads()
        let flow = SSHTmuxInboundFlow(highWater: 100, lowWater: 40)
        flow.start(reading: reads.request)
        XCTAssertEqual(reads.requested, 1)
    }

    func testOutputBelowTheHighWaterMarkKeepsReading() {
        let reads = Reads()
        let flow = SSHTmuxInboundFlow(highWater: 100, lowWater: 40)
        flow.start(reading: reads.request)
        for _ in 0..<2 {
            flow.delivered(30)
            flow.readOn()
        }
        XCTAssertEqual(reads.requested, 3)
    }

    func testOutputPastTheHighWaterMarkStopsReadingUntilTheFeedDrainsBelowTheLowOne() {
        let reads = Reads()
        let flow = SSHTmuxInboundFlow(highWater: 100, lowWater: 40)
        flow.start(reading: reads.request)
        for _ in 0..<2 {
            flow.delivered(60)
            flow.readOn()
        }
        XCTAssertEqual(reads.requested, 2, "a read was asked for past the high-water mark")

        flow.fed(60)
        XCTAssertEqual(reads.requested, 2, "reading resumed above the low-water mark")
        flow.fed(30)
        XCTAssertEqual(reads.requested, 3, "reading never resumed once the feed drained")
        flow.fed(30)
        XCTAssertEqual(reads.requested, 3, "a drained feed asked for a second read")
    }

    /// The channel's startup text and stderr aren't fed to the session, so they never hold reading back.
    func testOutputThatIsntFedKeepsReading() {
        let reads = Reads()
        let flow = SSHTmuxInboundFlow(highWater: 100, lowWater: 40)
        flow.start(reading: reads.request)
        flow.readOn()
        XCTAssertEqual(reads.requested, 2)
    }

    /// A transport's next channel doesn't inherit the last one's stalled reading.
    func testANewStartForgetsTheLastChannelsUnfedOutput() {
        let reads = Reads()
        let flow = SSHTmuxInboundFlow(highWater: 100, lowWater: 40)
        flow.start(reading: reads.request)
        flow.delivered(150)
        flow.readOn()
        flow.start(reading: reads.request)
        flow.delivered(10)
        flow.readOn()
        XCTAssertEqual(reads.requested, 3, "the new channel's reading stayed stalled")
    }

    func testNothingIsReadBeforeTheStart() {
        let flow = SSHTmuxInboundFlow(highWater: 100, lowWater: 40)
        flow.delivered(10)
        flow.fed(10)
        let reads = Reads()
        flow.start(reading: reads.request)
        XCTAssertEqual(reads.requested, 1)
    }
}
