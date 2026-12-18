import XCTest
@testable import VoiceMux

/// Stop cancels Nano's pass in flight, and Nano throws when cancelled: that pass ended as asked, not failed.
final class GhosttyCohereNanoPassFailureTests: XCTestCase {
    func testAPassThatThrowsWhileDictatingFailed() {
        XCTAssertTrue(GhosttyCohereNanoDictationState.passFailed(cancelled: false, isCurrent: true, stopping: false))
    }

    func testAPassStopCutShortDidNotFail() {
        XCTAssertFalse(GhosttyCohereNanoDictationState.passFailed(cancelled: true, isCurrent: true, stopping: true))
        XCTAssertFalse(GhosttyCohereNanoDictationState.passFailed(cancelled: false, isCurrent: true, stopping: true))
    }

    func testAPassOfACancelledOrReplacedDictationDidNotFail() {
        XCTAssertFalse(GhosttyCohereNanoDictationState.passFailed(cancelled: true, isCurrent: true, stopping: false))
        XCTAssertFalse(GhosttyCohereNanoDictationState.passFailed(cancelled: false, isCurrent: false, stopping: false))
    }
}
