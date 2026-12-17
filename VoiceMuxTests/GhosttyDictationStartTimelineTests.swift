import XCTest
@testable import VoiceMux

final class GhosttyDictationStartTimelineTests: XCTestCase {
    private let millisecond: UInt64 = 1_000_000

    func testListeningReportsEachStepSinceTouchDown() {
        var timeline = GhosttyDictationStartTimeline()
        XCTAssertNil(timeline.mark(.touchDown, at: 1_000 * millisecond))
        XCTAssertNil(timeline.mark(.audioSessionOn, at: 1_040 * millisecond))
        XCTAssertNil(timeline.mark(.tap, at: 1_120 * millisecond))
        XCTAssertNil(timeline.mark(.engineStarted, at: 1_200 * millisecond))
        XCTAssertNil(timeline.mark(.analyzerStarted, at: 1_450 * millisecond))

        let report = timeline.mark(.listening, at: 1_500 * millisecond)

        XCTAssertEqual(report?.map(\.0), [
            "anchor", "touch_down_ms", "audio_session_on_ms", "tap_ms", "engine_started_ms", "analyzer_started_ms",
            "listening_ms"
        ])
        XCTAssertEqual(report?.map(\.1), ["touch_down", "0.0", "40.0", "120.0", "200.0", "450.0", "500.0"])
    }

    func testAStepAfterListeningIsLoggedAlone() {
        var timeline = GhosttyDictationStartTimeline()
        _ = timeline.mark(.touchDown, at: 0)
        _ = timeline.mark(.listening, at: 300 * millisecond)

        let late = timeline.mark(.firstBuffer, at: 420 * millisecond)

        XCTAssertEqual(late?.map(\.0), ["late_step", "since_touch_down_ms"])
        XCTAssertEqual(late?.map(\.1), ["first_buffer", "420.0"])
        XCTAssertNil(timeline.mark(.firstBuffer, at: 500 * millisecond), "only a step's first time counts")
    }

    func testATapWithoutATouchStartsItsOwnTimeline() {
        var timeline = GhosttyDictationStartTimeline()
        _ = timeline.mark(.tap, at: 2_000 * millisecond)
        let report = timeline.mark(.listening, at: 2_250 * millisecond)

        XCTAssertEqual(report?.first?.1, "tap")
        XCTAssertEqual(report?.last?.1, "250.0")
    }

    func testATapLongAfterALetGoTouchStartsAgain() {
        var timeline = GhosttyDictationStartTimeline()
        _ = timeline.mark(.touchDown, at: 0)
        _ = timeline.mark(.tap, at: 11_000 * millisecond)

        XCTAssertEqual(timeline.anchor, .tap)
    }

    func testASecondTapStartsANewDictation() {
        var timeline = GhosttyDictationStartTimeline()
        _ = timeline.mark(.touchDown, at: 0)
        _ = timeline.mark(.tap, at: 100 * millisecond)
        _ = timeline.mark(.listening, at: 200 * millisecond)
        _ = timeline.mark(.tap, at: 5_000 * millisecond)

        XCTAssertEqual(timeline.anchor, .tap)
        XCTAssertFalse(timeline.isReported)
    }

    func testStepsBeforeAnyTouchOrTapAreDropped() {
        var timeline = GhosttyDictationStartTimeline()

        XCTAssertNil(timeline.mark(.enginePrepared, at: 0))
        XCTAssertNil(timeline.mark(.listening, at: 0))
        XCTAssertNil(timeline.anchor)
    }

    func testDeliveriesCountWhatReachedTheComposer() {
        var tally = GhosttyDictationDeliveryTally()
        var shown: [String] = []
        tally.deliver("hello", to: { shown.append($0) })
        tally.deliver("hello there", to: { shown.append($0) })
        tally.deliver("hello", to: nil)

        XCTAssertEqual(shown, ["hello", "hello there"])
        XCTAssertEqual(tally.hypotheses, 3)
        XCTAssertEqual(tally.delivered, 2)
        XCTAssertEqual(tally.longestDraftCharacters, 11)
        XCTAssertEqual(tally.lastDraftCharacters, 11)

        tally.flush(id: 1)
        XCTAssertEqual(tally, GhosttyDictationDeliveryTally())
    }
}
