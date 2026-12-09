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

/// The pinch to resize text: which pinches the terminal takes, and what each step of one is.
final class GhosttyTextPinchTests: XCTestCase {
    /// On, every window takes a pinch to resize text, one pane or many; off, only a split window takes the pane
    /// zoom pinch, as before.
    func testAPinchToResizeTextWorksOnEveryWindowAndPaneZoomOnlyOnASplitOne() {
        XCTAssertTrue(GhosttyTextPinch.isPinchEnabled(resizesText: true, zoomsPanes: false, paneCount: 1))
        XCTAssertTrue(GhosttyTextPinch.isPinchEnabled(resizesText: true, zoomsPanes: false, paneCount: 2))
        XCTAssertTrue(GhosttyTextPinch.isPinchEnabled(resizesText: false, zoomsPanes: true, paneCount: 2))
        XCTAssertFalse(GhosttyTextPinch.isPinchEnabled(resizesText: false, zoomsPanes: true, paneCount: 1))
        XCTAssertFalse(GhosttyTextPinch.isPinchEnabled(resizesText: false, zoomsPanes: false, paneCount: 2))
    }

    /// A pinch to resize text stops a glide as it starts, reports its scale while the fingers move and its end
    /// when they lift, and never zooms, whatever the zoom shown.
    func testAPinchToResizeTextStopsTheGlideThenReportsItsScaleAndNeverZooms() {
        var gesture = GhosttyPinchZoomGesture()
        XCTAssertEqual(gesture.action(for: .began, scale: 1, isZoomed: false, resizesText: true), .stopGlide)
        XCTAssertEqual(
            gesture.action(for: .changed, scale: 1.6, isZoomed: false, resizesText: true), .resizeText(scale: 1.6)
        )
        XCTAssertEqual(
            gesture.action(for: .changed, scale: 0.5, isZoomed: true, resizesText: true), .resizeText(scale: 0.5)
        )
        XCTAssertEqual(gesture.action(for: .ended, scale: 0.5, isZoomed: true, resizesText: true), .endTextResize)
        XCTAssertEqual(gesture.action(for: .cancelled, scale: 1, isZoomed: false, resizesText: true), .endTextResize)
        XCTAssertNil(gesture.action(for: .possible, scale: 1, isZoomed: false, resizesText: true))

        // Off, the same pinch zooms the pane and reports no end.
        XCTAssertEqual(gesture.action(for: .changed, scale: 1.6, isZoomed: false), .zoom(true))
        XCTAssertNil(gesture.action(for: .ended, scale: 1.6, isZoomed: false))
    }
}
