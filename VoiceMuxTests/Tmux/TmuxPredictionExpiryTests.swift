@testable import VoiceMux
import XCTest

final class TmuxPredictionExpiryTests: XCTestCase {
    func testFirstPredictedKeyStartsTheTimer() {
        var expiry = TmuxPredictionExpiry()
        XCTAssertFalse(expiry.isRunning)
        XCTAssertTrue(expiry.keySent(to: TmuxPaneID(1), predicting: true))
        XCTAssertTrue(expiry.isRunning)
        XCTAssertFalse(expiry.keySent(to: TmuxPaneID(2), predicting: true))
    }

    func testKeyWithoutPredictionStartsNothing() {
        var expiry = TmuxPredictionExpiry()
        XCTAssertFalse(expiry.keySent(to: TmuxPaneID(1), predicting: false))
        XCTAssertFalse(expiry.isRunning)
    }

    func testTickKeepsRunningWhileGuessesArePending() {
        var expiry = TmuxPredictionExpiry()
        _ = expiry.keySent(to: TmuxPaneID(1), predicting: true)

        XCTAssertEqual(expiry.ticked(changed: false, pending: true), [])
        XCTAssertTrue(expiry.isRunning)
    }

    func testExpiredGuessesRedrawTheirPanesAndStopTheTimer() {
        var expiry = TmuxPredictionExpiry()
        _ = expiry.keySent(to: TmuxPaneID(1), predicting: true)
        _ = expiry.keySent(to: TmuxPaneID(3), predicting: true)

        XCTAssertEqual(expiry.ticked(changed: true, pending: false), [TmuxPaneID(1), TmuxPaneID(3)])
        XCTAssertFalse(expiry.isRunning)
        XCTAssertTrue(expiry.keySent(to: TmuxPaneID(1), predicting: true))
    }

    func testStopRedrawsEveryPredictedPane() {
        var expiry = TmuxPredictionExpiry()
        _ = expiry.keySent(to: TmuxPaneID(2), predicting: true)
        XCTAssertEqual(expiry.stop(), [TmuxPaneID(2)])
        XCTAssertFalse(expiry.isRunning)
    }

    func testTickIntervalIsWithinTheExpiryBudget() {
        XCTAssertGreaterThanOrEqual(TmuxPredictionExpiry.interval, .milliseconds(50))
        XCTAssertLessThanOrEqual(TmuxPredictionExpiry.interval, .milliseconds(100))
    }
}
