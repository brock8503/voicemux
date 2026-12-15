import XCTest
@testable import VoiceMux

/// A second review of the same card is a review of its own: the first one's time limit doesn't end it.
final class AgentTranscriptReviewTests: XCTestCase {
    func testTwoReviewsOfTheSameCardAreNotTheSameReview() {
        let first = AgentTranscriptReview(cardID: "t1")
        let second = AgentTranscriptReview(cardID: "t1")
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(first, first)
        XCTAssertEqual(second.cardID, "t1")
    }
}
