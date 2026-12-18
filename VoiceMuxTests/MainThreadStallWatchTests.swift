import Darwin
import Foundation
import Synchronization
import XCTest

@testable import VoiceMux

/// A resume that hung the main thread for good (1 in about 9,000 in the gate) left nothing in the app's log to say
/// where it was stuck. The watch samples every thread's stack from off the main thread once main stops answering.
final class MainThreadStallWatchTests: XCTestCase {
    /// Main blocked in the kernel, as on a lock or a sync wait that never returns: its stack, read from another
    /// thread, shows the function that blocked.
    func testAnotherThreadReadsTheStackOfAMainThreadBlockedInTheKernel() throws {
        let release = DispatchSemaphore(value: 0)
        let sampled = Mutex<[ThreadStackSampler.ThreadStack]>([])
        DispatchQueue.global().async {
            Thread.sleep(forTimeInterval: 0.2)
            sampled.withLock { $0 = ThreadStackSampler.sampleAllThreads() }
            release.signal()
        }
        Self.blockMainOnASemaphoreForTheSampler(release)

        let threads = sampled.withLock { $0 }
        let main = try XCTUnwrap(threads.first { $0.isMain }, "the sample had no main thread: \(threads)")
        XCTAssertTrue(
            main.frames.contains { $0.contains("blockMainOnASemaphoreForTheSampler") },
            "main's stack missed the function blocking it:\n\(main.frames.joined(separator: "\n"))"
        )
        XCTAssertGreaterThan(threads.count, 1, "the sample read main alone, not every thread")
    }

    /// A stall past the threshold is reported once with main's stack, then its end with how long it lasted.
    func testAStallOfMainIsReportedWithItsStackAndItsEnd() throws {
        let events = Mutex<[MainThreadStallWatch.Event]>([])
        let seen = DispatchSemaphore(value: 0)
        let ended = expectation(description: "the stall's end was reported")
        ended.assertForOverFulfill = false // a later stall's end, on a loaded Mac
        let watch = MainThreadStallWatch(threshold: 0.3, tick: 0.05) { event in
            events.withLock { $0.append(event) }
            switch event {
            case .stalled: seen.signal()
            case .ended: ended.fulfill()
            }
        }
        watch.start()
        defer { watch.stop() }
        // The watch's first answer from main, so the stall below is the first it sees.
        let settleStart = DispatchTime.now().uptimeNanoseconds
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        // Main stays stuck until the watch has reported it. The watch's utility thread can be kept off the CPU for
        // over a second on a busy gate Mac (2026-12-18: no report at all during a fixed 1 s stall), so a stall of a
        // fixed length can end before the watch ever looks.
        let stallStart = DispatchTime.now().uptimeNanoseconds
        let reported = Self.stallMainUntilTheWatchSeesIt(seen, cap: 10)
        let stalled = Double(DispatchTime.now().uptimeNanoseconds - stallStart) / 1_000_000_000
        XCTAssertTrue(reported, "the watch never reported a stall of main that lasted \(stalled) s")
        wait(for: [ended], timeout: 10)
        let sinceSettle = Double(DispatchTime.now().uptimeNanoseconds - settleStart) / 1_000_000_000

        // Only the reports up to the first end are this stall's. A loaded Mac can starve main again afterwards, and
        // the watch rightly reports that too (a second 0.37 s stall on the M6, 2026-12-18).
        let reports = events.withLock { $0 }
        let end = try XCTUnwrap(reports.firstIndex { $0.isEnd }, "no end reported: \(reports)")
        let all = Array(reports[...end])
        XCTAssertEqual(all.count, 2, "expected one stall and its end: \(reports)")
        guard case .stalled(let stalledFor, let threads) = all.first else {
            return XCTFail("the first report was not the stall: \(reports)")
        }
        XCTAssertGreaterThanOrEqual(stalledFor, 0.3)
        let main = try XCTUnwrap(threads.first { $0.isMain })
        XCTAssertTrue(
            main.frames.contains { $0.contains("stallMainUntilTheWatchSeesIt") },
            "the stall's main stack missed the stalling function:\n\(main.frames.joined(separator: "\n"))"
        )
        guard case .ended(let lasted) = all.last else { return XCTFail("no end reported: \(all)") }
        // The watch times a stall from the ping it sent after main last answered to main's answer. Main answered
        // only after the report, so that is at least the threshold. The ping can go out in the settle run's last
        // moments, before the stall's own clock starts (2.77 s against 2.61 s under load, 2026-12-18), but never
        // before the settle run began: main answers every earlier ping inside it.
        XCTAssertGreaterThanOrEqual(lasted, 0.3, "the watch's stall lasted \(lasted) s, under its threshold")
        XCTAssertLessThanOrEqual(
            lasted, sinceSettle, "the watch's stall lasted \(lasted) s, over the \(sinceSettle) s since main settled"
        )
    }

    /// A main thread that keeps answering is never reported.
    func testAMainThreadThatAnswersIsNotReported() {
        let events = Mutex<[MainThreadStallWatch.Event]>([])
        let watch = MainThreadStallWatch(threshold: 0.3, tick: 0.05) { event in events.withLock { $0.append(event) } }
        watch.start()
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        watch.stop()
        XCTAssertTrue(events.withLock { $0.isEmpty }, "a main thread that answered was reported")
    }

    @inline(never)
    private static func blockMainOnASemaphoreForTheSampler(_ release: DispatchSemaphore) {
        _ = release.wait(timeout: .now() + 5)
    }

    /// Blocks main until the watch signals `seen`, for up to `cap` seconds; true when it did.
    @inline(never)
    private static func stallMainUntilTheWatchSeesIt(_ seen: DispatchSemaphore, cap: TimeInterval) -> Bool {
        seen.wait(timeout: .now() + cap) == .success
    }
}

private extension MainThreadStallWatch.Event {
    var isEnd: Bool {
        if case .ended = self { return true }
        return false
    }
}
