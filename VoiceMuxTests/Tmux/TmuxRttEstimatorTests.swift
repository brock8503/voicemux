@testable import VoiceMux
import XCTest

final class TmuxRttEstimatorTests: XCTestCase {
    func testNoValueBeforeFirstSample() {
        let estimator = TmuxRttEstimator()
        XCTAssertNil(estimator.medianMilliseconds)
    }

    func testMedianOfLastEight() {
        var estimator = TmuxRttEstimator()
        estimator.record(.milliseconds(40))
        XCTAssertEqual(estimator.medianMilliseconds, 40)

        // Ten samples: only the last eight (30...100) count.
        for ms in [900, 800, 30, 40, 50, 60, 70, 80, 90, 100] {
            estimator.record(.milliseconds(ms))
        }
        // The middle two of 30...100 are 60 and 70.
        XCTAssertEqual(estimator.medianMilliseconds, 65)
    }

    func testOneSlowSampleDoesNotMoveTheMedian() {
        var estimator = TmuxRttEstimator()
        for ms in [200, 210, 190, 205, 195, 200, 2_000] {
            estimator.record(.milliseconds(ms))
        }
        XCTAssertEqual(estimator.medianMilliseconds, 200)
    }

    func testSubMillisecondAndHugeSamplesClamp() {
        var estimator = TmuxRttEstimator()
        estimator.record(.microseconds(300))
        XCTAssertEqual(estimator.medianMilliseconds, 0)
        estimator.record(.seconds(1_000_000_000))
        estimator.record(.seconds(1_000_000_000))
        XCTAssertEqual(estimator.medianMilliseconds, UInt32.max)
    }
}
