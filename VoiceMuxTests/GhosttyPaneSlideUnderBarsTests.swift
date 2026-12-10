@testable import VoiceMux
import XCTest

/// A pane's slide stops with the cursor's row at the foot of the top bars, except in landscape when no row fits
/// between the bars and the cover: there it may slide on under the bars, so the cursor's row still shows.
final class GhosttyPaneSlideUnderBarsTests: XCTestCase {
    private func limit(
        hiddenTop: CGFloat = 84, visible: CGFloat = 400, cover: CGFloat, landscape: Bool = true
    ) -> CGFloat {
        GhosttyPaneScrollGeometry.slideHiddenTop(
            hiddenTop: hiddenTop, visibleHeight: visible, cover: cover, cellHeight: 17.7, isLandscape: landscape
        )
    }

    /// With room for a row between the bars and the cover, the slide keeps to the bars' foot.
    func testWithRoomForARowTheSlideKeepsToTheBarsFoot() {
        XCTAssertEqual(limit(cover: 270), 84)
        XCTAssertEqual(limit(cover: 400 - 84 - 17.7), 84)
    }

    /// In landscape with no row's room left, the slide may go under the bars.
    func testInLandscapeWithNoRoomTheSlideGoesUnderTheBars() {
        XCTAssertEqual(limit(cover: 313), 0)
        XCTAssertEqual(limit(cover: 400 - 84 - 17), 0)
    }

    /// In portrait it never does, nor with nothing over the terminal.
    func testInPortraitOrUncoveredTheSlideKeepsToTheBarsFoot() {
        XCTAssertEqual(limit(cover: 313, landscape: false), 84)
        XCTAssertEqual(limit(visible: 50, cover: 0), 84)
    }
}
