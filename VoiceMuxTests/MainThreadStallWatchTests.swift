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
        let ended = expectation(description: "the stall's end was reported")
        let watch = MainThreadStallWatch(threshold: 0.3, tick: 0.05) { event in
            events.withLock { $0.append(event) }
            if case .ended = event { ended.fulfill() }
        }
        watch.start()
        defer { watch.stop() }
        // The watch's first answer from main, so the stall below is the first it sees.
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        let stallStart = DispatchTime.now().uptimeNanoseconds
        Self.stallMainForTheWatch(seconds: 1)
        let stalled = Double(DispatchTime.now().uptimeNanoseconds - stallStart) / 1_000_000_000
        wait(for: [ended], timeout: 3)

        let seen = events.withLock { $0 }
        XCTAssertEqual(seen.count, 2, "expected one stall and its end: \(seen)")
        guard case .stalled(let stalledFor, let threads) = seen.first else {
            return XCTFail("the first report was not the stall: \(seen)")
        }
        XCTAssertGreaterThanOrEqual(stalledFor, 0.3)
        let main = try XCTUnwrap(threads.first { $0.isMain })
        XCTAssertTrue(
            main.frames.contains { $0.contains("stallMainForTheWatch") },
            "the stall's main stack missed the stalling function:\n\(main.frames.joined(separator: "\n"))"
        )
        guard case .ended(let lasted) = seen.last else { return XCTFail("no end reported: \(seen)") }
        // The watch times a stall from the ping it sent after main last answered. Its utility thread can wake late
        // under load, so that ping can go out after the stall began (0.893 s of 1 on a busy gate Mac, 2026-12-18) or
        // just before it: the watch's length is the test's own within a few ticks, either way.
        XCTAssertEqual(lasted, stalled, accuracy: 0.25, "the watch's stall lasted \(lasted) s, the test's \(stalled) s")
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

    @inline(never)
    private static func stallMainForTheWatch(seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }
}
