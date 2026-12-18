import XCTest
@testable import VoiceMux

final class GhosttyDictationRollingWindowTests: XCTestCase {
    private let rate = 100

    func testAPassWaitsForAQuarterSecondOfNewAudio() {
        var window = GhosttyDictationRollingWindow(sampleRate: rate)
        XCTAssertFalse(window.hasNewAudio(count: 24))
        XCTAssertTrue(window.hasNewAudio(count: 25))
        window.heard(count: 100)
        XCTAssertFalse(window.hasNewAudio(count: 110))
        XCTAssertTrue(window.hasNewAudio(count: 125))
    }

    func testAudioWithinTheSpanIsNeverCut() {
        let window = GhosttyDictationRollingWindow(sampleRate: rate)
        XCTAssertNil(window.cut(in: [Float](repeating: 0.5, count: 2500)))
    }

    func testAudioOverTheSpanIsCutAtItsQuietestMomentNearTheEnd() {
        let window = GhosttyDictationRollingWindow(sampleRate: rate)
        var tail = [Float](repeating: 0.5, count: 2600)
        for index in 2340 ..< 2350 { tail[index] = 0 }
        for index in 100 ..< 110 { tail[index] = 0 }
        XCTAssertEqual(window.cut(in: tail), 2345)
    }

    func testKeptTextLeadsWhatLaterPassesHear() {
        var window = GhosttyDictationRollingWindow(sampleRate: rate)
        XCTAssertEqual(window.words(withTail: " list the panes "), "list the panes")
        window.commit("open a window", count: 2345)
        XCTAssertEqual(window.committedEnd, 2345)
        XCTAssertEqual(window.words(withTail: "and list the panes"), "open a window and list the panes")
        XCTAssertEqual(window.words(withTail: ""), "open a window")
        window.commit("then", count: 100)
        XCTAssertEqual(window.committedEnd, 2445)
        XCTAssertEqual(window.words(withTail: "stop"), "open a window then stop")
    }
}
