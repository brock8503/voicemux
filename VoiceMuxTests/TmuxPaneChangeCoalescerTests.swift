@testable import VoiceMux
import XCTest

final class TmuxPaneChangeCoalescerTests: XCTestCase {
    /// A clock the test moves, timers it fires and a main queue it drains.
    private final class Harness: @unchecked Sendable {
        var now = DispatchTime(uptimeNanoseconds: 1_000_000_000)
        var timers: [(deadline: DispatchTime, work: () -> Void, cancelled: Bool)] = []
        var mainWork: [() -> Void] = []
        var delivered: [TmuxPaneID] = []

        lazy var coalescer = TmuxPaneChangeCoalescer(
            scheduler: .init(
                now: { [unowned self] in now },
                schedule: { [unowned self] deadline, work in
                    timers.append((deadline, work, false))
                    let index = timers.count - 1
                    return { [unowned self] in timers[index].cancelled = true }
                },
                main: { [unowned self] work in mainWork.append(work) }
            ),
            deliver: { [unowned self] paneID in delivered.append(paneID) }
        )

        func advance(milliseconds: UInt64) {
            now = DispatchTime(uptimeNanoseconds: now.uptimeNanoseconds + milliseconds * 1_000_000)
            for index in timers.indices where !timers[index].cancelled && timers[index].deadline <= now {
                timers[index].cancelled = true
                timers[index].work()
            }
        }

        func drainMain() {
            let work = mainWork
            mainWork.removeAll()
            work.forEach { $0() }
        }
    }

    func testAChangeAfterQuietHopsAtOnce() {
        let harness = Harness()
        harness.coalescer.paneChanged(TmuxPaneID(1))
        harness.drainMain()
        XCTAssertEqual(harness.delivered, [TmuxPaneID(1)])
        XCTAssertTrue(harness.timers.isEmpty)
    }

    /// 500 changes inside 10 ms (one reprint) make one hop that names each changed pane once.
    func testABurstOfChangesIsOneHopPerPane() {
        let harness = Harness()
        harness.coalescer.paneChanged(TmuxPaneID(1))
        harness.drainMain()
        harness.delivered.removeAll()

        for index in 0..<500 {
            if index % 50 == 0 { harness.advance(milliseconds: 1) }
            harness.coalescer.paneChanged(TmuxPaneID(index.isMultiple(of: 2) ? 1 : 2))
        }
        XCTAssertEqual(harness.timers.count, 1, "one pending hop, not one per change")
        harness.drainMain()
        XCTAssertEqual(harness.delivered, [])

        harness.advance(milliseconds: 6)
        harness.drainMain()
        XCTAssertEqual(harness.delivered, [TmuxPaneID(1), TmuxPaneID(2)])
    }

    func testAChangeAfterTheHopMakesASecondHop() {
        let harness = Harness()
        harness.coalescer.paneChanged(TmuxPaneID(1))
        harness.coalescer.paneChanged(TmuxPaneID(1))
        harness.advance(milliseconds: 16)
        harness.coalescer.paneChanged(TmuxPaneID(1))
        harness.advance(milliseconds: 16)
        harness.drainMain()
        XCTAssertEqual(harness.delivered, [TmuxPaneID(1), TmuxPaneID(1), TmuxPaneID(1)])
    }

    /// Hops come no closer than the interval while output streams: 100 ms of changes every millisecond is at most
    /// one hop per 16 ms.
    func testStreamingHopsAtMostOncePerFrame() {
        let harness = Harness()
        var hops = 0
        for _ in 0..<100 {
            harness.coalescer.paneChanged(TmuxPaneID(3))
            harness.advance(milliseconds: 1)
            hops += harness.mainWork.count
            harness.drainMain()
        }
        XCTAssertLessThanOrEqual(hops, 100 / 16 + 1)
        XCTAssertGreaterThanOrEqual(hops, 100 / 16)
    }

    func testNothingIsDeliveredAfterStop() {
        let harness = Harness()
        harness.coalescer.paneChanged(TmuxPaneID(1))
        harness.drainMain()
        harness.coalescer.paneChanged(TmuxPaneID(1))
        harness.coalescer.stop()
        harness.advance(milliseconds: 32)
        harness.coalescer.paneChanged(TmuxPaneID(1))
        harness.advance(milliseconds: 32)
        harness.drainMain()
        XCTAssertEqual(harness.delivered, [TmuxPaneID(1)])
    }

    /// The real queues: a burst on the writer queue reaches main as one delivery after the first. The clock stands
    /// still, so a writer thread held up mid-burst (as under a loaded full run, here for 20 ms) doesn't outlast the
    /// interval and hop again; and nothing follows once the coalescer stops and main drains, however late main runs.
    func testRealQueuesDeliverABurstOnce() {
        let queue = DispatchQueue(label: "TmuxPaneChangeCoalescerTests")
        let start = DispatchTime.now()
        let delivered = expectation(description: "delivered")
        delivered.expectedFulfillmentCount = 2
        delivered.assertForOverFulfill = true
        let coalescer = TmuxPaneChangeCoalescer(queue: queue, now: { start }) { _ in
            XCTAssertTrue(Thread.isMainThread)
            delivered.fulfill()
        }
        queue.async {
            coalescer.paneChanged(TmuxPaneID(7))
            Thread.sleep(forTimeInterval: 0.02)
            for _ in 0..<500 { coalescer.paneChanged(TmuxPaneID(7)) }
        }
        wait(for: [delivered], timeout: 10)
        queue.sync { coalescer.stop() }
        let drained = expectation(description: "main drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 10)
    }

    func testOutputSyncSummaryIsWrittenAtMostOnceASecond() {
        var stats = TmuxOutputSyncStats()
        let start = DispatchTime(uptimeNanoseconds: 5_000_000_000)
        func at(_ milliseconds: UInt64) -> DispatchTime {
            DispatchTime(uptimeNanoseconds: start.uptimeNanoseconds + milliseconds * 1_000_000)
        }
        XCTAssertNil(stats.summaryIfDue(at: start, syncs: { 0 }))
        stats.changes = 400
        stats.hops = 50
        XCTAssertNil(stats.summaryIfDue(at: at(500), syncs: { XCTFail("read early"); return 0 }))
        XCTAssertEqual(
            stats.summaryIfDue(at: at(1_020), syncs: { 48 }),
            .init(changes: 400, hops: 50, syncs: 48, windowMilliseconds: 1_020)
        )
        XCTAssertEqual(stats.changes, 0)
        XCTAssertNil(stats.summaryIfDue(at: at(1_500), syncs: { 0 }))
    }
}
