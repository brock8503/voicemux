import XCTest

@testable import VoiceMux

final class GhosttyPinchZoomGestureTests: XCTestCase {
    func testOneToggleInPerGesture() {
        var gesture = GhosttyPinchZoomGesture()
        XCTAssertNil(gesture.update(scale: 1.1))
        XCTAssertEqual(gesture.update(scale: 1.3), true)
        XCTAssertNil(gesture.update(scale: 1.6))
        XCTAssertNil(gesture.update(scale: 0.5))
    }

    func testOneToggleOutPerGesture() {
        var gesture = GhosttyPinchZoomGesture()
        XCTAssertEqual(gesture.update(scale: 0.7), false)
        XCTAssertNil(gesture.update(scale: 0.5))
        XCTAssertNil(gesture.update(scale: 1.5))
    }

    func testResetAllowsTheNextGesture() {
        var gesture = GhosttyPinchZoomGesture()
        XCTAssertEqual(gesture.update(scale: 1.3), true)
        gesture.reset()
        XCTAssertEqual(gesture.update(scale: 0.7), false)
    }

    func testAQuickPinchOutAfterAPinchInIsSentBeforeTheZoomShows() {
        var gesture = GhosttyPinchZoomGesture()
        XCTAssertEqual(gesture.zoomChange(scale: 1.3, isZoomed: false), true)
        gesture.reset()
        // The window still shows unzoomed: the pinch out is read against the pinch in.
        XCTAssertEqual(gesture.zoomChange(scale: 0.7, isZoomed: false), false)
    }

    func testAToggleMatchingTheShownZoomIsIgnored() {
        var gesture = GhosttyPinchZoomGesture()
        XCTAssertNil(gesture.zoomChange(scale: 1.3, isZoomed: true))
        gesture.reset()
        XCTAssertEqual(gesture.zoomChange(scale: 0.7, isZoomed: true), false)
        gesture.reset()
        XCTAssertNil(gesture.zoomChange(scale: 0.7, isZoomed: false))
    }

    func testAPinchInAfterTheZoomChangedAnotherWayIsSent() {
        var gesture = GhosttyPinchZoomGesture()
        XCTAssertEqual(gesture.zoomChange(scale: 1.3, isZoomed: false), true)
        gesture.reset()
        gesture.observeZoomChange()
        // The window is unzoomed again by the pane menu, outside any pinch.
        gesture.observeZoomChange()
        XCTAssertEqual(gesture.zoomChange(scale: 1.3, isZoomed: false), true)
    }

    /// A pinch's start stops a wide window's sideways glide, and past the threshold it zooms the pane, in or out:
    /// the same at every terminal width, as the rule takes none.
    func testAPinchStopsTheGlideThenZoomsThePane() {
        var gesture = GhosttyPinchZoomGesture()
        XCTAssertEqual(gesture.action(for: .began, scale: 1, isZoomed: false), .stopGlide)
        XCTAssertNil(gesture.action(for: .changed, scale: 1.1, isZoomed: false))
        XCTAssertEqual(gesture.action(for: .changed, scale: 1.3, isZoomed: false), .zoom(true))
        XCTAssertNil(gesture.action(for: .changed, scale: 1.6, isZoomed: false))
        XCTAssertNil(gesture.action(for: .ended, scale: 1.6, isZoomed: true))

        XCTAssertEqual(gesture.action(for: .began, scale: 1, isZoomed: true), .stopGlide)
        XCTAssertEqual(gesture.action(for: .changed, scale: 0.7, isZoomed: true), .zoom(false))
        XCTAssertNil(gesture.action(for: .cancelled, scale: 0.7, isZoomed: true))
    }
}
