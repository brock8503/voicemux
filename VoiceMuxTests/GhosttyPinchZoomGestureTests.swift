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
}
