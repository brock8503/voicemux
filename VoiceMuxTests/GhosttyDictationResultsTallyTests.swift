import CoreMedia
import XCTest
@testable import VoiceMux

final class GhosttyDictationResultsTallyTests: XCTestCase {
    private let millisecond: UInt64 = 1_000_000

    func testWordsWhileSpeakingCountBeforeStop() {
        var tally = GhosttyDictationResultsTally()
        tally.listening(at: 100 * millisecond)
        tally.result(isFinal: false, characters: 4, sentCharacters: 4, at: 400 * millisecond)
        tally.result(isFinal: false, characters: 4, sentCharacters: 4, at: 700 * millisecond)
        tally.stopped(at: 1_000 * millisecond)
        tally.result(isFinal: false, characters: 4, sentCharacters: 4, at: 1_050 * millisecond)
        tally.result(isFinal: true, characters: 4, sentCharacters: 4, at: 1_200 * millisecond)

        XCTAssertEqual(tally.volatileCount, 3)
        XCTAssertEqual(tally.volatileBeforeStopCount, 2)
        XCTAssertEqual(tally.finalCount, 1)
        XCTAssertEqual(tally.listeningToFirstVolatileMilliseconds, 300)
        XCTAssertEqual(tally.stopToFirstResultMilliseconds, 50)
    }

    func testWordsOnlyAfterStopShowNoneBeforeIt() {
        var tally = GhosttyDictationResultsTally()
        tally.listening(at: 0)
        tally.stopped(at: 2_000 * millisecond)
        tally.result(isFinal: false, characters: 4, sentCharacters: 4, at: 2_300 * millisecond)
        tally.result(isFinal: true, characters: 4, sentCharacters: 4, at: 2_400 * millisecond)

        XCTAssertEqual(tally.volatileCount, 1)
        XCTAssertEqual(tally.volatileBeforeStopCount, 0)
        XCTAssertEqual(tally.listeningToFirstVolatileMilliseconds, 2_300)
        XCTAssertEqual(tally.stopToFirstResultMilliseconds, 300)
    }

    func testNothingHeardHasNoTimings() {
        var tally = GhosttyDictationResultsTally()
        tally.listening(at: 0)
        tally.stopped(at: millisecond)

        XCTAssertEqual(tally.volatileCount, 0)
        XCTAssertEqual(tally.finalCount, 0)
        XCTAssertNil(tally.listeningToFirstVolatileMilliseconds)
        XCTAssertNil(tally.stopToFirstResultMilliseconds)
    }

    func testOnlyTheFirstListeningAndStopCount() {
        var tally = GhosttyDictationResultsTally()
        tally.listening(at: 0)
        tally.listening(at: 500 * millisecond)
        tally.stopped(at: 1_000 * millisecond)
        tally.stopped(at: 1_500 * millisecond)
        tally.result(isFinal: false, characters: 4, sentCharacters: 4, at: 1_100 * millisecond)

        XCTAssertEqual(tally.listeningToFirstVolatileMilliseconds, 1_100)
        XCTAssertEqual(tally.stopToFirstResultMilliseconds, 100)
    }

    func testLengthsOfWhatWasHeardAndPassedOn() {
        var tally = GhosttyDictationResultsTally()
        tally.result(isFinal: false, characters: 5, sentCharacters: 5, at: 0)
        tally.result(isFinal: false, characters: 12, sentCharacters: 12, at: 0)
        tally.result(isFinal: true, characters: 10, sentCharacters: 10, at: 0)
        tally.result(isFinal: false, characters: 0, sentCharacters: 10, at: 0)
        tally.result(isFinal: true, characters: 0, sentCharacters: 0, at: 0)

        XCTAssertEqual(tally.longestVolatileCharacters, 12)
        XCTAssertEqual(tally.finalCharacters, 10)
        XCTAssertEqual(tally.sentCount, 4, "a result leaving the transcript empty passes nothing on")
        XCTAssertEqual(tally.lastSentCharacters, 10)
    }

    func testAResultRepeatingFinalAudioCountsAsOverlapping() {
        var tally = GhosttyDictationResultsTally()
        tally.result(AttributedString("Here is an example"), isFinal: true, range: seconds(0, 2), sentCharacters: 18)
        tally.result(AttributedString(" you"), isFinal: false, range: seconds(2, 2.5), sentCharacters: 22)
        tally.result(AttributedString("ample you"), isFinal: false, range: seconds(1.6, 2.5), sentCharacters: 27)

        XCTAssertEqual(tally.overlappingFinalCount, 1)
        XCTAssertEqual(tally.longestOverlapMilliseconds, 400, accuracy: 0.5)
        XCTAssertEqual(tally.longestVolatileCharacters, 9)
        XCTAssertEqual(tally.finalCharacters, 18)
    }

    private func seconds(_ start: Double, _ end: Double) -> CMTimeRange {
        CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 1_000),
            end: CMTime(seconds: end, preferredTimescale: 1_000)
        )
    }
}
