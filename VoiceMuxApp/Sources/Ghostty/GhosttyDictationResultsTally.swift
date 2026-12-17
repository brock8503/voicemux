import CoreMedia
import Foundation

/// How a dictation's results arrived, for the log: counts and timings only, never what was heard. It tells a
/// recogniser that reports words while the user speaks from one whose words all come once Stop is tapped.
struct GhosttyDictationResultsTally: Equatable {
    private(set) var volatileCount = 0
    private(set) var finalCount = 0
    /// Volatile results that came before Stop, while the user could still see them arrive.
    private(set) var volatileBeforeStopCount = 0
    /// The longest volatile result and all final results together, in characters.
    private(set) var longestVolatileCharacters = 0
    private(set) var finalCharacters = 0
    /// Transcripts passed on to the composer (a result that leaves the transcript empty passes nothing), and the
    /// last one's length.
    private(set) var sentCount = 0
    private(set) var lastSentCharacters = 0
    private var listeningAt: UInt64?
    private var stoppedAt: UInt64?
    private var firstVolatileAt: UInt64?
    private var firstResultAfterStopAt: UInt64?

    /// Listening began (nanoseconds, as `GhosttyRuntimeTrace.nowNanos()`). Only the first call counts.
    mutating func listening(at now: UInt64) {
        if listeningAt == nil { listeningAt = now }
    }

    /// Stop was tapped. Only the first call counts.
    mutating func stopped(at now: UInt64) {
        if stoppedAt == nil { stoppedAt = now }
    }

    /// Results whose audio starts before the end of what final results have covered, as a volatile result that
    /// repeats words already final would, and the most audio any of them repeated.
    private(set) var overlappingFinalCount = 0
    private(set) var longestOverlapMilliseconds: Double = 0
    private var finalEnd: CMTime?

    /// A result, leaving a transcript of `sentCharacters` to pass on when it isn't empty.
    mutating func result(
        _ text: AttributedString, isFinal: Bool, range: CMTimeRange, sentCharacters: Int,
        at now: UInt64 = GhosttyRuntimeTrace.nowNanos()
    ) {
        if let finalEnd, range.start.isNumeric, range.start < finalEnd {
            overlappingFinalCount += 1
            longestOverlapMilliseconds = max(longestOverlapMilliseconds, (finalEnd - range.start).seconds * 1_000)
        }
        if isFinal, range.end.isNumeric { finalEnd = max(finalEnd ?? range.end, range.end) }
        result(isFinal: isFinal, characters: text.characters.count, sentCharacters: sentCharacters, at: now)
    }

    /// A result of `characters`, leaving a transcript of `sentCharacters` to pass on when it isn't empty.
    mutating func result(isFinal: Bool, characters: Int, sentCharacters: Int, at now: UInt64) {
        if sentCharacters > 0 {
            sentCount += 1
            lastSentCharacters = sentCharacters
        }
        if isFinal {
            finalCount += 1
            finalCharacters += characters
        } else {
            volatileCount += 1
            longestVolatileCharacters = max(longestVolatileCharacters, characters)
            if stoppedAt == nil { volatileBeforeStopCount += 1 }
            if firstVolatileAt == nil { firstVolatileAt = now }
        }
        if stoppedAt != nil, firstResultAfterStopAt == nil { firstResultAfterStopAt = now }
    }

    /// Milliseconds from listening to the first volatile result; nil without both.
    var listeningToFirstVolatileMilliseconds: Double? {
        Self.milliseconds(from: listeningAt, to: firstVolatileAt)
    }

    /// Milliseconds from Stop to the first result after it; nil without both.
    var stopToFirstResultMilliseconds: Double? {
        Self.milliseconds(from: stoppedAt, to: firstResultAfterStopAt)
    }

    /// Logs the tally as `dictation results`, with how the dictation ended.
    func log(id: UInt64, end: StaticString) {
        VoiceMuxLog.info(.dictation, "results", [
            "id": id, "end": "\(end)",
            "volatile": volatileCount, "volatile_before_stop": volatileBeforeStopCount, "final": finalCount,
            "longest_volatile_chars": longestVolatileCharacters, "final_chars": finalCharacters,
            "sent": sentCount, "last_sent_chars": lastSentCharacters,
            "overlapping_final": overlappingFinalCount,
            "longest_overlap_ms": String(format: "%.1f", longestOverlapMilliseconds),
            "listening_to_first_volatile_ms": Self.label(listeningToFirstVolatileMilliseconds),
            "stop_to_first_result_ms": Self.label(stopToFirstResultMilliseconds)
        ])
    }

    private static func milliseconds(from start: UInt64?, to end: UInt64?) -> Double? {
        guard let start, let end, end >= start else { return nil }
        return Double(end - start) / 1_000_000
    }

    private static func label(_ milliseconds: Double?) -> String {
        milliseconds.map { String(format: "%.1f", $0) } ?? "none"
    }
}

/// What reached the composer from a dictation, for the log: how many drafts went to its live text and draft, and
/// their lengths. Counts only, never the words.
struct GhosttyDictationDeliveryTally: Equatable {
    private(set) var hypotheses = 0
    private(set) var delivered = 0
    private(set) var longestDraftCharacters = 0
    private(set) var lastDraftCharacters = 0

    /// Passes `draft` on to `onTranscript`, which updates the composer's live text, counting it when it's there.
    mutating func deliver(_ draft: String, to onTranscript: ((String) -> Void)?) {
        hypotheses += 1
        guard let onTranscript else { return }
        delivered += 1
        longestDraftCharacters = max(longestDraftCharacters, draft.count)
        lastDraftCharacters = draft.count
        onTranscript(draft)
    }

    /// Logs the tally as `dictation delivered` when any hypothesis came, and starts again.
    mutating func flush(id: UInt64) {
        defer { self = Self() }
        guard hypotheses > 0 else { return }
        VoiceMuxLog.info(.dictation, "delivered", [
            "id": id, "hypotheses": hypotheses, "delivered": delivered,
            "longest_draft_chars": longestDraftCharacters, "last_draft_chars": lastDraftCharacters
        ])
    }
}
