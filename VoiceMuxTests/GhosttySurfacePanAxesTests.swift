@testable import VoiceMux
import XCTest

/// Over a terminal wider than the screen a drag may go both ways at once, as a map pans, except on the rails within
/// 20 degrees of either axis, as a scroll view's directional lock.
final class GhosttySurfacePanAxesTests: XCTestCase {
    private typealias Gesture = GhosttySurfacePanGesture

    private func axis(_ x: CGFloat, _ y: CGFloat, current: Gesture.Axis? = nil, diagonal: Bool = true) -> Gesture.Axis? {
        Gesture.axis(forTranslation: CGPoint(x: x, y: y), currentAxis: current, allowsDiagonal: diagonal)
    }

    /// A drag off both rails goes both ways; one within 20 degrees of an axis keeps to that axis.
    func testADragOffBothRailsGoesBothWays() {
        XCTAssertEqual(axis(-40, 40), .both)
        XCTAssertEqual(axis(30, -20), .both)
        XCTAssertEqual(axis(-20, 200), .vertical)
        XCTAssertEqual(axis(-200, 20), .horizontal)
        XCTAssertEqual(axis(0, 12), .vertical)
        XCTAssertEqual(axis(12, 0), .horizontal)
    }

    /// The rails are 20 degrees wide either side of each axis.
    func testTheRailsAreTwentyDegreesWide() {
        let inside = tan(19 * CGFloat.pi / 180), outside = tan(21 * CGFloat.pi / 180)
        XCTAssertEqual(axis(100, 100 * inside), .horizontal)
        XCTAssertEqual(axis(100, 100 * outside), .both)
        XCTAssertEqual(axis(100 * inside, -100), .vertical)
        XCTAssertEqual(axis(100 * outside, -100), .both)
    }

    /// Too short a drag is nothing yet.
    func testAShortDragIsNothingYet() {
        XCTAssertNil(axis(3, 4))
    }

    /// Once a drag is on a rail it stays on it until the finger lifts, however it turns; a drag going both ways
    /// stays going both ways.
    func testADragKeepsItsRailUntilTheFingerLifts() {
        XCTAssertEqual(axis(5, 80, current: .vertical), .vertical)
        XCTAssertEqual(axis(80, 80, current: .vertical), .vertical)
        XCTAssertEqual(axis(0, 90, current: .horizontal), .horizontal)
        XCTAssertEqual(axis(90, 0, current: .both), .both)
        XCTAssertEqual(axis(0, 90, current: .both), .both)
    }

    /// At the screen's width a drag never goes both ways: it waits until one axis plainly leads, as before.
    func testAtTheScreensWidthADragNeverGoesBothWays() {
        for (x, y) in [(-40, 40), (30, -20), (100, 70), (70, 100)] as [(CGFloat, CGFloat)] {
            XCTAssertNotEqual(axis(x, y, diagonal: false), .both, "\(x), \(y)")
        }
        XCTAssertNil(axis(-40, 40, diagonal: false))
        XCTAssertEqual(axis(-20, 200, diagonal: false), .vertical)
        XCTAssertEqual(axis(-200, 20, diagonal: false), .horizontal)
    }

    /// The pane's history scrolls on a drag going both ways or up and down, never on the sideways rail; at the
    /// screen's width only on a vertical one, as before.
    func testThePanesScrollBeginsOffTheSidewaysRail() {
        func begins(_ x: CGFloat, _ y: CGFloat, diagonal: Bool) -> Bool {
            Gesture.routeForwardingScrollShouldBegin(
                forVelocity: .zero, translation: CGPoint(x: x, y: y), allowsDiagonal: diagonal
            )
        }
        XCTAssertTrue(begins(-40, 40, diagonal: true))
        XCTAssertTrue(begins(0, 40, diagonal: true))
        XCTAssertFalse(begins(-200, 20, diagonal: true))
        XCTAssertFalse(begins(-40, 40, diagonal: false))
        XCTAssertTrue(begins(0, 40, diagonal: false))

        func beginsBySpeed(_ x: CGFloat, _ y: CGFloat) -> Bool {
            Gesture.routeForwardingScrollShouldBegin(
                forVelocity: CGPoint(x: x, y: y), translation: .zero, allowsDiagonal: true
            )
        }
        XCTAssertTrue(beginsBySpeed(300, 300))
        XCTAssertFalse(beginsBySpeed(900, 30))
        XCTAssertFalse(beginsBySpeed(2, 3))
    }
}
