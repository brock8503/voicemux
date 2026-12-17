import XCTest
@testable import VoiceMux

/// The navigation menu's list stops at 420 points, except at accessibility text sizes, where it takes the room it has.
final class TerminalNavigationListHeightTests: XCTestCase {
    private func height(available: CGFloat, accessibility: Bool) -> CGFloat {
        TerminalNavigationListHeight.maxHeight(available: available, minimum: 52, isAccessibilitySize: accessibility)
    }

    func testTheListStopsAtTheUsualCapAtOrdinarySizes() {
        XCTAssertEqual(height(available: 640, accessibility: false), 420)
    }

    func testTheListTakesTheRoomItHasAtAccessibilitySizes() {
        XCTAssertEqual(height(available: 640, accessibility: true), 640)
    }

    func testTheListIsNeverShorterThanOneRow() {
        XCTAssertEqual(height(available: 20, accessibility: true), 52)
        XCTAssertEqual(height(available: 20, accessibility: false), 52)
    }
}
