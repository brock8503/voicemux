@testable import VoiceMux
import XCTest

final class GhosttyHorizontalPanIndicatorTests: XCTestCase {
    func testTheThumbCoversTheShownPart() {
        let thumb = GhosttyHorizontalPanIndicatorView.thumbFrame(
            track: CGRect(x: 0, y: 0, width: 300, height: 3), shown: 0.25...0.75
        )
        XCTAssertEqual(thumb.minX, 75, accuracy: 0.001)
        XCTAssertEqual(thumb.width, 150, accuracy: 0.001)
        XCTAssertEqual(thumb.height, 3, accuracy: 0.001)
    }

    func testTheThumbFollowsTheTracksOrigin() {
        let thumb = GhosttyHorizontalPanIndicatorView.thumbFrame(
            track: CGRect(x: 20, y: 5, width: 200, height: 3), shown: 0.5...1
        )
        XCTAssertEqual(thumb, CGRect(x: 120, y: 5, width: 100, height: 3))
    }

    func testTheLabelIsTheWidthAsAWholePercent() {
        XCTAssertEqual(GhosttyHorizontalPanIndicatorView.label(widthFactor: 1.5), "150%")
        XCTAssertEqual(GhosttyHorizontalPanIndicatorView.label(widthFactor: 1.2349), "123%")
    }
}
