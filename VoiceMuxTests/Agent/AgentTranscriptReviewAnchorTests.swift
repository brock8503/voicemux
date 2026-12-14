import SwiftUI
import XCTest
@testable import VoiceMux

/// Where "Tap to review" leaves the card: at its title when it fits, at its foot, with its buttons, when it doesn't.
final class AgentTranscriptReviewAnchorTests: XCTestCase {
    func testACardThatFitsIsShownFromItsTitle() {
        XCTAssertEqual(AgentTranscriptView.reviewAnchor(cardHeight: 180, shownHeight: 400), .top)
    }

    func testACardTallerThanTheTranscriptIsShownFromItsButtons() {
        XCTAssertEqual(AgentTranscriptView.reviewAnchor(cardHeight: 360, shownHeight: 200), .bottom)
    }

    /// Before the card or the transcript is measured, it goes to the title, as it always did.
    func testAnUnmeasuredCardOrTranscriptIsShownFromItsTitle() {
        XCTAssertEqual(AgentTranscriptView.reviewAnchor(cardHeight: nil, shownHeight: 200), .top)
        XCTAssertEqual(AgentTranscriptView.reviewAnchor(cardHeight: 360, shownHeight: 0), .top)
    }
}
