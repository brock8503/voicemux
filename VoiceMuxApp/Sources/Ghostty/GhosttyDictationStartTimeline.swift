import Foundation

/// What a dictation's start cost, for the log: the milliseconds from the mic's touch-down (or the tap, when no
/// touch came first) to each step up to listening, as one `dictation start.timeline` line. Timings only.
struct GhosttyDictationStartTimeline: Equatable {
    enum Step: String, CaseIterable {
        case touchDown = "touch_down"
        case audioSessionOn = "audio_session_on"
        case enginePrepared = "engine_prepared"
        case tap
        case audioSessionActive = "audio_session_active"
        case engineStarted = "engine_started"
        case analyzerStarted = "analyzer_started"
        case firstBuffer = "first_buffer"
        case listening
    }

    /// A touch-down older than this when the tap comes belongs to a touch that was let go, not to this tap.
    static let touchToTapLimitNanos: UInt64 = 10_000_000_000

    private(set) var anchor: Step?
    private var anchorAt: UInt64 = 0
    private var marks: [Step: UInt64] = [:]
    private(set) var isReported = false

    /// Records `step`, the first time it comes, and returns the fields to log: the whole timeline once listening,
    /// or the step alone when it comes after listening, as a first buffer can. Nil when nothing is to be logged.
    mutating func mark(_ step: Step, at now: UInt64) -> [(String, String)]? {
        switch step {
        case .touchDown:
            begin(.touchDown, at: now)
            return nil
        case .tap where anchor != .touchDown || marks[.tap] != nil || now &- anchorAt > Self.touchToTapLimitNanos:
            begin(.tap, at: now)
            return nil
        default:
            guard anchor != nil, marks[step] == nil, now >= anchorAt else { return nil }
            marks[step] = now
        }
        if isReported {
            return [("late_step", step.rawValue), ("since_\(anchor?.rawValue ?? "")_ms", milliseconds(now))]
        }
        guard step == .listening else { return nil }
        isReported = true
        return report()
    }

    /// Each step so far, in the order steps come, as milliseconds since the anchor; a missing step is left out.
    func report() -> [(String, String)] {
        [("anchor", anchor?.rawValue ?? "none")] + Step.allCases.compactMap { step in
            marks[step].map { ("\(step.rawValue)_ms", milliseconds($0)) }
        }
    }

    private mutating func begin(_ step: Step, at now: UInt64) {
        anchor = step
        anchorAt = now
        marks = [step: now]
        isReported = false
    }

    private func milliseconds(_ time: UInt64) -> String {
        String(format: "%.1f", Double(time &- anchorAt) / 1_000_000)
    }
}

/// The app's one start timeline, marked from the mic button, the audio session, the capture and the recogniser.
final class GhosttyDictationStartClock: @unchecked Sendable {
    static let shared = GhosttyDictationStartClock()

    private let lock = NSLock()
    private var timeline = GhosttyDictationStartTimeline()

    func mark(_ step: GhosttyDictationStartTimeline.Step, at now: UInt64 = GhosttyRuntimeTrace.nowNanos()) {
        guard let pairs = lock.withLock({ timeline.mark(step, at: now) }) else { return }
        VoiceMuxLog.log(.info, .dictation, "start.timeline", pairs: pairs)
    }
}
