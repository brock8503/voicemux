import Foundation

/// What a rolling pass hears, for a model that doesn't stream (Settings' "Cohere Transcribe Nano"): dictation runs
/// it over the recording so far about once a second and shows what it heard as the words while you speak, then
/// over all of it at Stop. So a pass's cost doesn't grow with a long dictation, audio older than `maxSpan` is
/// heard once more, up to a quiet moment, and its text kept: later passes hear only what came after.
struct GhosttyDictationRollingWindow: Equatable {
    /// How often a pass starts, at most. A pass that takes longer starts the next one when it ends.
    static let interval: Duration = .seconds(1)
    /// The least new audio worth a pass: less than this since the last pass and the words can't have changed.
    static let minimumNewAudio = 0.25
    /// The most audio one pass hears, in seconds.
    static let maxSpan = 25.0
    /// How far back from the end of `maxSpan` the cut looks for a quiet moment, in seconds.
    static let cutSearch = 3.0
    /// The stretch the cut compares for quiet, in seconds.
    static let cutFrame = 0.1

    let sampleRate: Int
    /// The text of the audio before `committedEnd`, heard once and kept.
    private(set) var committedText = ""
    /// Where the audio later passes hear starts, in samples from the recording's start.
    private(set) var committedEnd = 0
    /// How much audio the last pass heard, in samples, so a pass with nothing new is skipped.
    private(set) var heardEnd = 0

    init(sampleRate: Int) {
        self.sampleRate = sampleRate
    }

    /// Whether `count` samples hold enough audio the last pass didn't hear.
    func hasNewAudio(count: Int) -> Bool {
        Double(count - heardEnd) >= Self.minimumNewAudio * Double(sampleRate)
    }

    /// How many samples of `tail`, the audio since `committedEnd`, to hear once and keep before the next pass,
    /// when it is over `maxSpan`: up to the middle of the quietest `cutFrame` in the `cutSearch` before the span's
    /// end. Nil while it fits.
    func cut(in tail: [Float]) -> Int? {
        let span = Int(Self.maxSpan * Double(sampleRate))
        guard tail.count > span else { return nil }
        let frame = max(1, Int(Self.cutFrame * Double(sampleRate)))
        var start = max(frame, span - Int(Self.cutSearch * Double(sampleRate)))
        var quietest = span
        var quietestEnergy = Float.greatestFiniteMagnitude
        while start + frame <= span {
            var energy: Float = 0
            for index in start ..< start + frame { energy += tail[index] * tail[index] }
            if energy < quietestEnergy {
                quietestEnergy = energy
                quietest = start + frame / 2
            }
            start += frame
        }
        return quietest
    }

    /// Keeps `text`, what the first `count` samples of the tail held (from `cut`), so later passes start after it.
    mutating func commit(_ text: String, count: Int) {
        committedText = Self.joined(committedText, text)
        committedEnd += count
    }

    /// Notes that a pass heard the first `count` samples.
    mutating func heard(count: Int) {
        heardEnd = count
    }

    /// The words to show: the kept text, then what the last pass heard after it.
    func words(withTail tail: String) -> String {
        Self.joined(committedText, tail)
    }

    private static func joined(_ head: String, _ tail: String) -> String {
        let head = head.trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = tail.trimmingCharacters(in: .whitespacesAndNewlines)
        if head.isEmpty { return tail }
        if tail.isEmpty { return head }
        return head + " " + tail
    }
}

/// What Stop cost with Nano, logged as `dictation.final`: the wait for the pass in flight and the microphone to
/// finish, then the final pass over the whole recording. Times only, never words.
struct GhosttyDictationStopTiming: Equatable {
    let waitMs: Int
    let transcribeMs: Int

    /// From Stop to the final words in the composer.
    var stopToFinalMs: Int { waitMs + transcribeMs }

    init(stopped: ContinuousClock.Instant, waited: ContinuousClock.Instant, finished: ContinuousClock.Instant) {
        waitMs = max(0, Int((waited - stopped) / .milliseconds(1)))
        transcribeMs = max(0, Int((finished - waited) / .milliseconds(1)))
    }
}
