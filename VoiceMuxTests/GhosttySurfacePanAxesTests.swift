@testable import VoiceMux
import XCTest

/// Over a terminal wider than the screen a drag goes wherever the finger goes, both ways at once as a map pans,
/// with no rails along either axis. At the screen's width a drag keeps to one axis, as before.
final class GhosttySurfacePanAxesTests: XCTestCase {
    private typealias Gesture = GhosttySurfacePanGesture

    private func axis(_ x: CGFloat, _ y: CGFloat, current: Gesture.Axis? = nil, diagonal: Bool = true) -> Gesture.Axis? {
        Gesture.axis(forTranslation: CGPoint(x: x, y: y), currentAxis: current, allowsDiagonal: diagonal)
    }

    /// Every drag past the slop goes both ways, however near an axis it runs.
    func testEveryDragGoesBothWays() {
        for (x, y) in [(-40, 40), (30, -20), (-20, 200), (-200, 20), (0, 12), (12, 0), (-6, 0), (0, -6)]
            as [(CGFloat, CGFloat)] {
            XCTAssertEqual(axis(x, y), .both, "\(x), \(y)")
        }
    }

    /// Too short a drag is nothing yet.
    func testAShortDragIsNothingYet() {
        XCTAssertNil(axis(3, 4))
    }

    /// A drag keeps its axis until the finger lifts, however it turns.
    func testADragKeepsItsAxisUntilTheFingerLifts() {
        XCTAssertEqual(axis(90, 0, current: .both), .both)
        XCTAssertEqual(axis(0, 90, current: .both), .both)
        XCTAssertEqual(axis(80, 80, current: .vertical, diagonal: false), .vertical)
        XCTAssertEqual(axis(0, 90, current: .horizontal, diagonal: false), .horizontal)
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

    /// The pane's history scrolls on every drag over a wide terminal, a sideways one too; at the screen's width
    /// only on a vertical one, as before.
    func testThePanesScrollBeginsOnEveryWideDrag() {
        func begins(_ x: CGFloat, _ y: CGFloat, diagonal: Bool) -> Bool {
            Gesture.routeForwardingScrollShouldBegin(
                forVelocity: .zero, translation: CGPoint(x: x, y: y), allowsDiagonal: diagonal
            )
        }
        XCTAssertTrue(begins(-40, 40, diagonal: true))
        XCTAssertTrue(begins(0, 40, diagonal: true))
        XCTAssertTrue(begins(-200, 20, diagonal: true))
        XCTAssertFalse(begins(-200, 20, diagonal: false))
        XCTAssertFalse(begins(-40, 40, diagonal: false))
        XCTAssertTrue(begins(0, 40, diagonal: false))

        func beginsBySpeed(_ x: CGFloat, _ y: CGFloat) -> Bool {
            Gesture.routeForwardingScrollShouldBegin(
                forVelocity: CGPoint(x: x, y: y), translation: .zero, allowsDiagonal: true
            )
        }
        XCTAssertTrue(beginsBySpeed(300, 300))
        XCTAssertTrue(beginsBySpeed(900, 30))
        XCTAssertFalse(beginsBySpeed(2, 3))
    }
}
