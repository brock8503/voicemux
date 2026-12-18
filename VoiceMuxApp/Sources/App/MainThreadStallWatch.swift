#if DEBUG
import Foundation
import Synchronization

/// Under UI tests, watches for a main thread that stops answering and logs every thread's stack once it has been
/// stuck for `threshold` (`ThreadStackSampler`). A resume hung the main thread for good about 1 in 9,000 gate runs,
/// and the app's log, kept by the gate on that failure, said nothing about where it was stuck.
///
/// A thread of its own sends main one reused work item each `tick` (no allocation on main: it stores a time), and
/// samples the stacks from off main when the answer is late.
final class MainThreadStallWatch: @unchecked Sendable {
    enum Event: Sendable {
        /// Main has not answered for `seconds`; every thread's stack as it was then.
        case stalled(seconds: Double, threads: [ThreadStackSampler.ThreadStack])
        /// Main answered again after a reported stall that lasted `seconds`.
        case ended(seconds: Double)
    }

    private let threshold: UInt64
    private let tick: TimeInterval
    private let report: @Sendable (Event) -> Void
    private let answeredAt = Atomic<UInt64>(0)
    private let running = Atomic<Bool>(false)
    private var ping: DispatchWorkItem?

    init(threshold: TimeInterval, tick: TimeInterval, report: @escaping @Sendable (Event) -> Void) {
        self.threshold = UInt64(threshold * 1_000_000_000)
        self.tick = tick
        self.report = report
        ping = DispatchWorkItem { [weak self] in self?.answeredAt.store(Self.now, ordering: .relaxed) }
    }

    /// Starts watching from the main thread under UI tests (`VOICEMUX_UI_TESTING`), logging what it sees.
    static func startForUITests() {
        guard VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TESTING"] == "1" else { return }
        shared.start()
    }

    private static let shared = MainThreadStallWatch(threshold: 3, tick: 0.5, report: log)

    func start() {
        guard !running.exchange(true, ordering: .relaxed) else { return }
        let thread = Thread { [weak self] in self?.watch() }
        thread.name = "voicemux.main-stall-watch"
        thread.qualityOfService = .utility
        thread.start()
    }

    func stop() { running.store(false, ordering: .relaxed) }

    private func watch() {
        guard let ping else { return }
        var sentAt = Self.now
        var stalledSince: UInt64?
        DispatchQueue.main.async(execute: ping)
        while running.load(ordering: .relaxed) {
            Thread.sleep(forTimeInterval: tick)
            let now = Self.now
            if answeredAt.load(ordering: .relaxed) >= sentAt {
                if let stalledSince {
                    report(.ended(seconds: Self.seconds(answeredAt.load(ordering: .relaxed) - stalledSince)))
                }
                stalledSince = nil
                sentAt = now
                DispatchQueue.main.async(execute: ping)
            } else if stalledSince == nil, now - sentAt >= threshold {
                stalledSince = sentAt
                report(.stalled(seconds: Self.seconds(now - sentAt), threads: ThreadStackSampler.sampleAllThreads()))
            }
        }
    }

    private static var now: UInt64 { DispatchTime.now().uptimeNanoseconds }

    private static func seconds(_ nanoseconds: UInt64) -> Double { Double(nanoseconds) / 1_000_000_000 }

    /// The app log only: thread names and symbols, nothing a terminal showed.
    private static func log(_ event: Event) {
        switch event {
        case .stalled(let seconds, let threads):
            VoiceMuxLog.warning(
                .app, "main.stall", ["seconds": String(format: "%.1f", seconds), "threads": threads.count]
            )
            for (index, thread) in threads.enumerated() {
                VoiceMuxLog.warning(.app, "main.stallThread", [
                    "index": index, "name": thread.name, "main": thread.isMain,
                    "frames": thread.frames.joined(separator: " | ")
                ])
            }
            VoiceMuxLog.flush()
        case .ended(let seconds):
            VoiceMuxLog.info(.app, "main.stallEnded", ["seconds": String(format: "%.1f", seconds)])
        }
    }
}
#endif
