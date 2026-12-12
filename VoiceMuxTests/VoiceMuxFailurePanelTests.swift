@testable import VoiceMux
import XCTest

final class VoiceMuxFailurePanelTests: XCTestCase {
    func testTheFailurePanelSaysSomethingWentWrongAndKeepsTheDetailsOutOfTheTitle() {
        let details = "DecodingError.keyNotFound(CodingKeys(stringValue: \"servers\"))"
        let panel = VoiceMuxFailurePanel(details: details, onBackToHome: {})
        XCTAssertEqual(VoiceMuxFailurePanel.title, "Something went wrong")
        XCTAssertFalse(panel.message.contains("DecodingError"))
        XCTAssertEqual(panel.details, details)
        XCTAssertEqual(VoiceMuxFailurePanel.copyDetails, "Copy Details")
        XCTAssertEqual(VoiceMuxFailurePanel.backToHome, "Back to Home")
    }

    func testWithNoHomeToGoBackToItOffersOnlyTheDetails() {
        XCTAssertNil(VoiceMuxFailurePanel(details: "x", onBackToHome: nil).onBackToHome)
    }
}
