import CoreMedia
import Speech
import XCTest
@testable import VoiceMux

/// A live result can start inside audio a final result already covered: the user's take showed "exampleample"
/// while dictating, the final text clean. The transcript keeps only the live words that end after what's final.
@available(iOS 26.0, *)
final class ProgressiveTranscriptOverlapTests: XCTestCase {
    func testLiveWordsInsideTheFinalizedAudioAreNotShownTwice() {
        var transcript = GhosttyComposerProgressiveTranscript()

        transcript.apply(Self.words([Word("For ", 0.0, 0.3), Word("example", 0.3, 0.9)]), isFinal: true)
        transcript.apply(Self.words([Word("ample", 0.6, 0.9), Word(" this", 0.9, 1.2)]), isFinal: false)

        XCTAssertEqual(transcript.text, "For example this")
    }

    func testLiveWordsAfterTheFinalizedAudioAreKept() {
        var transcript = GhosttyComposerProgressiveTranscript()

        transcript.apply(Self.words([Word("For ", 0.0, 0.3), Word("example", 0.3, 0.9)]), isFinal: true)
        transcript.apply(Self.words([Word(" this", 0.9, 1.2), Word(" works", 1.2, 1.6)]), isFinal: false)

        XCTAssertEqual(transcript.text, "For example this works")
    }

    func testAFinalResultInsideTheFinalizedAudioIsNotAddedTwice() {
        var transcript = GhosttyComposerProgressiveTranscript()

        transcript.apply(Self.words([Word("For ", 0.0, 0.3), Word("example", 0.3, 0.9)]), isFinal: true)
        transcript.apply(Self.words([Word("ample", 0.6, 0.9), Word(" this.", 0.9, 1.2)]), isFinal: true)

        XCTAssertEqual(transcript.text, "For example this.")
    }

    func testTextWithoutTimesIsKeptWhole() {
        var transcript = GhosttyComposerProgressiveTranscript()

        transcript.apply(Self.words([Word("For ", 0.0, 0.3), Word("example", 0.3, 0.9)]), isFinal: true)
        transcript.apply(AttributedString(" this"), isFinal: false)

        XCTAssertEqual(transcript.text, "For example this")
    }

    func testAWordWithoutAValidTimeDoesNotHideTheWordsAfterIt() {
        var transcript = GhosttyComposerProgressiveTranscript()
        var untimed = AttributedString(" example")
        untimed.audioTimeRange = CMTimeRange(start: .invalid, end: .invalid)

        transcript.apply(Self.words([Word("For", 0.0, 0.3)]) + untimed, isFinal: true)
        transcript.apply(Self.words([Word(" this", 0.9, 1.2)]), isFinal: false)

        XCTAssertEqual(transcript.text, "For example this")
    }

    private struct Word {
        let text: String
        let start: Double
        let end: Double

        init(_ text: String, _ start: Double, _ end: Double) {
            self.text = text
            self.start = start
            self.end = end
        }
    }

    private static func words(_ words: [Word]) -> AttributedString {
        words.reduce(into: AttributedString()) { text, word in
            var run = AttributedString(word.text)
            run.audioTimeRange = CMTimeRange(
                start: CMTime(seconds: word.start, preferredTimescale: 1_000),
                end: CMTime(seconds: word.end, preferredTimescale: 1_000)
            )
            text += run
        }
    }
}
