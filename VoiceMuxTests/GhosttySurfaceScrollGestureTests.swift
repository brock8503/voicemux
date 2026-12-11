import CoreGraphics
import UIKit
import XCTest
@testable import VoiceMux

final class GhosttySurfaceScrollGestureTests: XCTestCase {
    /// The keyboard's layout pass runs inside its animation; the pane's own frames must not join it.
    @MainActor
    func testPaneContainerLayoutInsideAnotherAnimationAnimatesNoPaneFrames() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 440, height: 900))
        let container = GhosttyPaneScrollContainerView(frame: CGRect(x: 0, y: 0, width: 440, height: 512))
        window.addSubview(container)
        window.isHidden = false
        container.layoutIfNeeded()

        UIView.animate(withDuration: 1) {
            container.frame = CGRect(x: 0, y: 0, width: 440, height: 795)
            container.layoutIfNeeded()
        }

        XCTAssertFalse(container.subviews.isEmpty)
        for subview in container.subviews {
            XCTAssertNil(subview.layer.animationKeys(), "\(type(of: subview)) frame was animated")
        }
        window.isHidden = true
    }

    func testPaneScrollGeometryRejectsUnsizedDisplayViewport() {
        XCTAssertNil(GhosttyPaneScrollGeometry.displayViewportSize(for: .zero))
        XCTAssertNil(GhosttyPaneScrollGeometry.displayViewportSize(for: CGRect(x: 0, y: 0, width: 120, height: 0)))
        XCTAssertNil(GhosttyPaneScrollGeometry.displayViewportSize(for: CGRect(x: 0, y: 0, width: 0, height: 240)))
        XCTAssertNil(GhosttyPaneScrollGeometry.displayViewportSize(for: CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 240)))
    }

    func testPaneScrollGeometryReturnsPositiveDisplayViewport() {
        XCTAssertEqual(
            GhosttyPaneScrollGeometry.displayViewportSize(for: CGRect(x: 0, y: 0, width: 120, height: 240)),
            CGSize(width: 120, height: 240)
        )
    }

    func testVerticalDominantVelocityAllowsRouteForwardingPanToBegin() {
        XCTAssertTrue(GhosttySurfacePanGesture.verticalScrollShouldBegin(forVelocity: CGPoint(x: 30, y: 80)))
        XCTAssertFalse(GhosttySurfacePanGesture.horizontalNavigationShouldBegin(forVelocity: CGPoint(x: 30, y: 80)))
    }

    func testHorizontalDominantVelocityAllowsWindowPanToBegin() {
        XCTAssertTrue(GhosttySurfacePanGesture.horizontalNavigationShouldBegin(forVelocity: CGPoint(x: 120, y: 40)))
        XCTAssertFalse(GhosttySurfacePanGesture.verticalScrollShouldBegin(forVelocity: CGPoint(x: 120, y: 40)))
    }

    func testSurfaceContainerPanRejectsSingleWindow() {
        XCTAssertFalse(
            GhosttySurfacePanGesture.surfaceContainerPanShouldBegin(
                topLevelCount: 1,
                velocity: CGPoint(x: 120, y: 0)
            )
        )
    }

    func testSurfaceContainerPanAllowsZeroVelocityForTranslationDrivenNavigation() {
        XCTAssertTrue(
            GhosttySurfacePanGesture.surfaceContainerPanShouldBegin(
                topLevelCount: 2,
                velocity: .zero
            )
        )
    }

    func testSurfaceContainerPanRejectsVerticalIntent() {
        XCTAssertFalse(
            GhosttySurfacePanGesture.surfaceContainerPanShouldBegin(
                topLevelCount: 2,
                velocity: CGPoint(x: 30, y: 120)
            )
        )
    }

    /// Over the screen's width a sideways drag pans the wide window; at it, the drag still switches windows.
    func testAHorizontalDragPansOnlyOverTheScreensWidth() {
        XCTAssertFalse(GhosttySurfacePanGesture.horizontalDragPans(widthFactor: 1))
        XCTAssertTrue(GhosttySurfacePanGesture.horizontalDragPans(widthFactor: 1.1))
    }

    func testZeroVelocityDoesNotCommitPanAxis() {
        XCTAssertFalse(GhosttySurfacePanGesture.horizontalNavigationShouldBegin(forVelocity: .zero))
        XCTAssertFalse(GhosttySurfacePanGesture.verticalScrollShouldBegin(forVelocity: .zero))
    }

    func testRouteForwardingPanUsesTranslationForSlowVerticalDrag() {
        XCTAssertTrue(
            GhosttySurfacePanGesture.routeForwardingScrollShouldBegin(
                forVelocity: .zero,
                translation: CGPoint(x: 2, y: 12)
            )
        )
    }

    func testRouteForwardingPanRejectsResolvedHorizontalTranslation() {
        XCTAssertFalse(
            GhosttySurfacePanGesture.routeForwardingScrollShouldBegin(
                forVelocity: CGPoint(x: 0, y: 120),
                translation: CGPoint(x: 12, y: 2)
            )
        )
    }

    func testSmallTranslationDoesNotResolveGestureAxis() {
        XCTAssertNil(
            GhosttySurfacePanGesture.axis(
                forTranslation: CGPoint(x: 2, y: 5)
            )
        )
    }

    func testVerticalDominantTranslationResolvesVerticalAxis() {
        XCTAssertEqual(
            GhosttySurfacePanGesture.axis(
                forTranslation: CGPoint(x: 4, y: 12)
            ),
            .vertical
        )
    }

    func testHorizontalDominantTranslationResolvesHorizontalAxis() {
        XCTAssertEqual(
            GhosttySurfacePanGesture.axis(
                forTranslation: CGPoint(x: 12, y: 4)
            ),
            .horizontal
        )
    }

    func testAxisResolutionPreservesExistingDecision() {
        XCTAssertEqual(
            GhosttySurfacePanGesture.axis(
                forTranslation: CGPoint(x: 100, y: 1),
                currentAxis: .vertical
            ),
            .vertical
        )
    }

    func testZeroTranslationProducesNoScrollEvent() {
        var gesture = GhosttyRouteForwardingScrollGesture()

        XCTAssertTrue(
            gesture.events(
                forTranslation: .zero
            ).isEmpty
        )
    }

    func testFirstVerticalDragStartsPreciseScrollSession() {
        var gesture = GhosttyRouteForwardingScrollGesture()

        let events = gesture.events(
            forTranslation: CGPoint(x: 0, y: 12)
        )

        XCTAssertEqual(events.count, 1)
        let event = events.first
        XCTAssertEqual(event?.deltaX, 0)
        XCTAssertEqual(event?.deltaY, 24)
        XCTAssertEqual(event?.mods, .init(precision: true, momentum: .began))
    }

    func testCustomPreciseScaleAppliesToEmittedDeltas() {
        var gesture = GhosttyRouteForwardingScrollGesture(preciseScale: 1)

        let events = gesture.events(
            forTranslation: CGPoint(x: 0, y: 12)
        )

        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.deltaY, 12)
    }

    func testDefaultPreciseScaleMatchesLongStandingValue() {
        XCTAssertEqual(GhosttyRouteForwardingScrollGesture().preciseScale, 2)
        XCTAssertEqual(GhosttyRouteForwardingScrollGesture.defaultPreciseScale, 2)
    }

    func testSecondVerticalDragContinuesPreciseScrollSession() {
        var gesture = GhosttyRouteForwardingScrollGesture()

        _ = gesture.events(
            forTranslation: CGPoint(x: 0, y: 12)
        )
        let events = gesture.events(
            forTranslation: CGPoint(x: 0, y: -4)
        )

        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.deltaY, -8)
        XCTAssertEqual(events.first?.mods, .init(precision: true, momentum: .changed))
    }

    func testTinyVerticalDeltasAreAccumulatedUntilDispatchable() {
        var gesture = GhosttyRouteForwardingScrollGesture()

        XCTAssertTrue(
            gesture.events(
                forTranslation: CGPoint(x: 0, y: 0.2)
            ).isEmpty
        )

        let events = gesture.events(
            forTranslation: CGPoint(x: 0, y: 0.3)
        )

        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.deltaY, 1)
        XCTAssertEqual(events.first?.mods, .init(precision: true, momentum: .began))
    }

    func testHorizontalNavigationUsesTranslationDirection() {
        XCTAssertEqual(
            GhosttySurfacePanGesture.windowNavigationDirection(
                forTranslation: CGPoint(x: -72, y: 4),
                velocity: CGPoint(x: -120, y: 0),
                axis: .horizontal,
                didNavigate: false
            ),
            .next
        )

        XCTAssertEqual(
            GhosttySurfacePanGesture.windowNavigationDirection(
                forTranslation: CGPoint(x: 72, y: 4),
                velocity: CGPoint(x: 120, y: 0),
                axis: .horizontal,
                didNavigate: false
            ),
            .previous
        )
    }

    func testHorizontalNavigationCanUseFlingVelocityBeforeLargeTranslation() {
        XCTAssertEqual(
            GhosttySurfacePanGesture.windowNavigationDirection(
                forTranslation: CGPoint(x: -18, y: 2),
                velocity: CGPoint(x: -520, y: 20),
                axis: .horizontal,
                didNavigate: false
            ),
            .next
        )
    }

    func testHorizontalNavigationRequiresHorizontalIntent() {
        XCTAssertNil(
            GhosttySurfacePanGesture.windowNavigationDirection(
                forTranslation: CGPoint(x: 80, y: 2),
                velocity: CGPoint(x: 600, y: 0),
                axis: .vertical,
                didNavigate: false
            )
        )
    }

    func testHorizontalNavigationIsSuppressedAfterNavigationFires() {
        XCTAssertNil(
            GhosttySurfacePanGesture.windowNavigationDirection(
                forTranslation: CGPoint(x: -120, y: 0),
                velocity: CGPoint(x: -700, y: 0),
                axis: .horizontal,
                didNavigate: true
            )
        )
    }

    func testHorizontalNavigationRejectsAmbiguousDiagonalMovement() {
        XCTAssertNil(
            GhosttySurfacePanGesture.windowNavigationDirection(
                forTranslation: CGPoint(x: 58, y: 54),
                velocity: CGPoint(x: 300, y: 290),
                axis: .horizontal,
                didNavigate: false
            )
        )
    }

    func testEndedPhaseClosesActiveScrollSessionEvenWithZeroFinalDelta() {
        var gesture = GhosttyRouteForwardingScrollGesture()

        _ = gesture.events(
            forTranslation: CGPoint(x: 0, y: 4)
        )
        let events = gesture.events(
            forTranslation: .zero,
            phase: .ended
        )

        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.deltaY, 0)
        XCTAssertEqual(events.first?.mods, .init(precision: true, momentum: .ended))
    }

    func testCancelledPhaseClosesActiveScrollSessionWithFinalDelta() {
        var gesture = GhosttyRouteForwardingScrollGesture()

        _ = gesture.events(
            forTranslation: CGPoint(x: 0, y: 4)
        )
        let events = gesture.events(
            forTranslation: CGPoint(x: 0, y: -3),
            phase: .cancelled
        )

        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.deltaY, -6)
        XCTAssertEqual(events.first?.mods, .init(precision: true, momentum: .cancelled))
    }

    func testResetStartsNextVerticalScrollSessionFresh() {
        var gesture = GhosttyRouteForwardingScrollGesture()

        _ = gesture.events(
            forTranslation: CGPoint(x: 0, y: 4)
        )
        gesture.reset()
        let events = gesture.events(
            forTranslation: CGPoint(x: 0, y: 2)
        )

        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.deltaY, 4)
        XCTAssertEqual(events.first?.mods, .init(precision: true, momentum: .began))
    }

    /// On the short screen a finger at the bottom keeps its offset when rows come in below it, and Ghostty's viewport
    /// goes to the row that offset maps to in the grown document: the rows under the finger stay. Here 20-point rows,
    /// a 50-row viewport at row 550, and the finger 1.5 rows into the slide's room past the end.
    func testADragAtTheBottomHoldsItsRowWhenOutputArrives() throws {
        let held: CGFloat = 550 * 20 + 30
        let grown = GhosttySurfaceScrollState(total: 608, offset: 558, len: 50, cellOffset: 0)
        let position = try XCTUnwrap(GhosttyPaneScrollGeometry.position(
            forContentOffsetY: held, cellHeight: 20, state: grown, maxContentOffsetY: 558 * 20
        ))
        XCTAssertEqual(position.row, 551, "8 rows came: the viewport goes back to the rows under the finger")
        XCTAssertEqual(position.cellOffset, 0.5, accuracy: 0.001)

        // One row came, less than the finger's lift into the slide's room: the viewport stays at its bottom, and the
        // slide's lift, half a row now, keeps the rows where they were.
        let one = GhosttySurfaceScrollState(total: 601, offset: 551, len: 50, cellOffset: 0)
        let bottom = try XCTUnwrap(GhosttyPaneScrollGeometry.position(
            forContentOffsetY: held, cellHeight: 20, state: one, maxContentOffsetY: 551 * 20
        ))
        XCTAssertEqual(bottom.row, 551)
        XCTAssertEqual(bottom.cellOffset, 0)
    }

    /// Mid-drag at the bottom, the document is laid out from the frame on screen's scroll state, so rows a streamed
    /// line pushes into the history enter it with the frame that shows them: not before, when Ghostty's state has them
    /// first (the old picture moved a row against the drag for a frame, soak #3/#4), and not after, when the renderer
    /// drew them before the state was read again (the new picture did), and not with a viewport the drag just set up in
    /// the history while the bottom's frame is still on screen (the seam jumped by a burst of lines). Anything else is
    /// the live state: no frame's scroll to go by, a frame of the history (its rows keep their numbers), or a resize.
    func testADragsDocumentTakesRowsPushedIntoTheHistoryWithTheFrameThatShowsThem() {
        let shown = GhosttySurfaceScrollState(total: 600, offset: 550, len: 50, cellOffset: 0)
        let grown = GhosttySurfaceScrollState(total: 601, offset: 551, len: 50, cellOffset: 0)
        XCTAssertEqual(GhosttyPaneScrollGeometry.dragState(live: grown, shownFrame: shown), shown,
                       "the document took the pushed row before the frame that shows it")
        XCTAssertEqual(GhosttyPaneScrollGeometry.dragState(live: shown, shownFrame: grown), grown,
                       "the document waited for the state to take a row the frame on screen shows")
        XCTAssertEqual(GhosttyPaneScrollGeometry.dragState(live: grown, shownFrame: grown), grown)
        XCTAssertEqual(GhosttyPaneScrollGeometry.dragState(live: grown, shownFrame: nil), grown)

        // The drag just set the viewport up into the history and the frame on screen is still the bottom's: the seam
        // between the grid and the history stays where that frame puts it, not where a burst of lines the frame
        // doesn't show yet would.
        let upInTheHistory = GhosttySurfaceScrollState(total: 607, offset: 540, len: 50, cellOffset: 0.25)
        XCTAssertEqual(GhosttyPaneScrollGeometry.dragState(live: upInTheHistory, shownFrame: shown), shown,
                       "the seam moved with lines the frame on screen doesn't show")
        let resized = GhosttySurfaceScrollState(total: 601, offset: 561, len: 40, cellOffset: 0)
        XCTAssertEqual(GhosttyPaneScrollGeometry.dragState(live: resized, shownFrame: shown), resized)
        let shownUp = GhosttySurfaceScrollState(total: 600, offset: 500, len: 50, cellOffset: 0)
        XCTAssertEqual(GhosttyPaneScrollGeometry.dragState(live: grown, shownFrame: shownUp), grown,
                       "a frame of the history says nothing of the bottom's rows")

        // A frame drawn before the document the pane laid out (one from before the history came in, shown late under
        // load) is older than what the document already shows: it isn't the one rows enter with.
        let beforeTheHistory = GhosttySurfaceScrollState(total: 50, offset: 0, len: 50, cellOffset: 0)
        XCTAssertEqual(GhosttyPaneScrollGeometry.dragState(live: grown, shownFrame: beforeTheHistory, laidOut: shown), grown,
                       "the document went back to a frame from before the one it showed")
        XCTAssertEqual(GhosttyPaneScrollGeometry.dragState(live: grown, shownFrame: shown, laidOut: shown), shown)
    }

    /// Mid-drag the surface goes where the frame on screen drew its rows, not where the row the drag asked Ghostty
    /// for would put them, when that frame was drawn a row or more away and, put there, still covers the window. A
    /// drag crossing from the tall grid into the history asks for a row the renderer draws a frame or more later, and
    /// the frame before it, put where the new row's would go, moved the picture 3 to 12 rows for a frame (soak seed 5,
    /// 2026-12-08). Otherwise the surface stays where the drag puts it.
    func testMidDragTheSurfaceGoesWhereTheFrameOnScreenDrewItsRows() {
        let cell: CGFloat = 20
        let surface = 100 * cell
        let live = GhosttySurfaceScrollState(total: 967, offset: 884, len: 83, cellOffset: 0)
        let windowTop = 899.5 * cell
        func top(layout: CGFloat, frame: GhosttySurfaceScrollState?, live: GhosttySurfaceScrollState = live,
                 windowTop: CGFloat = windowTop, windowRows: CGFloat = 68) -> CGFloat {
            GhosttyPaneScrollGeometry.surfaceTop(
                layoutTop: layout, shownFrame: frame, live: live, cellHeight: cell, surfaceHeight: surface,
                windowTop: windowTop, windowBottom: windowTop + windowRows * cell, maxContentOffsetY: 2000 * cell
            )
        }
        // The grid's top row is 884; the frame on screen was drawn 12 rows up, at 872, and covers the window there.
        let drawnUp = GhosttySurfaceScrollState(total: 967, offset: 872, len: 83, cellOffset: 0)
        XCTAssertEqual(top(layout: 884 * cell, frame: drawnUp), 872 * cell, "the frame's rows moved 12 rows for a frame")
        // Drawn in the history part way down a row: its part of a row too.
        let partWay = GhosttySurfaceScrollState(total: 967, offset: 872, len: 83, cellOffset: 0.5)
        XCTAssertEqual(top(layout: 884 * cell, frame: partWay), 872.5 * cell)

        // The frame on screen is the one the drag asked for, or within a row of it: where the drag puts it.
        XCTAssertEqual(top(layout: 884 * cell, frame: live), 884 * cell)
        let nearly = GhosttySurfaceScrollState(total: 967, offset: 883, len: 83, cellOffset: 0.6)
        XCTAssertEqual(top(layout: 883.9 * cell, frame: nearly), 883.9 * cell)
        // Put where its rows belong it would leave part of the window bare: where the drag puts it.
        let followed = GhosttySurfaceScrollState(total: 979, offset: 896, len: 83, cellOffset: 0)
        let upInTheHistory = GhosttySurfaceScrollState(total: 979, offset: 888, len: 83, cellOffset: 0)
        XCTAssertEqual(top(layout: 888 * cell, frame: followed, live: upInTheHistory, windowTop: 888 * cell), 888 * cell,
                       "the window's top rows were left bare")
        // No frame's scroll, a resize, or a frame with rows the terminal no longer has (a clear): where the drag puts it.
        XCTAssertEqual(top(layout: 884 * cell, frame: nil), 884 * cell)
        let resized = GhosttySurfaceScrollState(total: 967, offset: 872, len: 80, cellOffset: 0)
        XCTAssertEqual(top(layout: 884 * cell, frame: resized), 884 * cell)
        let beforeAClear = GhosttySurfaceScrollState(total: 1200, offset: 872, len: 83, cellOffset: 0)
        XCTAssertEqual(top(layout: 884 * cell, frame: beforeAClear), 884 * cell)
    }

    /// A drag up past the bottom (the scroll view's bounce) asks Ghostty for no new row: the bottom row's frame is the
    /// one on screen, and the surface rides with the window there, however far past the end. Taking the frame's place
    /// once the bounce reached a row moved the picture a row in one frame, and back a row when that place no longer
    /// covered the window, at the drag's start, middle and release (build 31's recording, 2026-12-10).
    func testADragPastTheBottomKeepsTheSurfaceWithTheWindow() {
        let cell: CGFloat = 20
        let surface = 100 * cell
        let bottom = GhosttySurfaceScrollState(total: 967, offset: 884, len: 83, cellOffset: 0)
        let travel = 15 * cell
        let maxOffset = 884 * cell + travel
        for past in stride(from: CGFloat(0), through: 3 * cell, by: cell / 4) {
            let windowTop = maxOffset + past
            let layoutTop = GhosttyPaneScrollGeometry.surfaceOrigin(
                forContentOffsetY: windowTop, maxContentOffsetY: maxOffset, gridTravel: travel
            )
            let top = GhosttyPaneScrollGeometry.surfaceTop(
                layoutTop: layoutTop, shownFrame: bottom, live: bottom, cellHeight: cell, surfaceHeight: surface,
                windowTop: windowTop, windowBottom: windowTop + 68 * cell, maxContentOffsetY: maxOffset
            )
            XCTAssertEqual(top, layoutTop, "\(past / cell) rows past the bottom the surface left the window")
        }
    }

    func testPaneScrollGeometryMapsScrollbarStateToUIKitOffset() {
        let state = GhosttySurfaceScrollState(
            total: 100,
            offset: 12,
            len: 20,
            cellOffset: 0.5
        )

        XCTAssertEqual(
            GhosttyPaneScrollGeometry.contentOffsetY(
                for: state,
                cellHeight: 10,
                maxContentOffsetY: 800
            ),
            125
        )
    }

    func testPaneScrollGeometryMapsBottomStateToUIKitBottomOffset() {
        let state = GhosttySurfaceScrollState(
            total: 100,
            offset: 80,
            len: 20,
            cellOffset: 0
        )

        XCTAssertEqual(
            GhosttyPaneScrollGeometry.contentOffsetY(
                for: state,
                cellHeight: 10,
                maxContentOffsetY: 900
            ),
            900
        )
    }

    func testPaneScrollGeometryMapsScrollbarStateToScrollPosition() {
        let state = GhosttySurfaceScrollState(
            total: 100,
            offset: 12,
            len: 20,
            cellOffset: 0.5
        )

        XCTAssertEqual(
            GhosttyPaneScrollGeometry.position(for: state),
            GhosttyPaneScrollPosition(row: 12, cellOffset: 0.5)
        )
    }

    func testPaneScrollGeometryClampsMaxRowPositionToCellBoundary() {
        let state = GhosttySurfaceScrollState(
            total: 100,
            offset: 90,
            len: 20,
            cellOffset: 0.5
        )

        XCTAssertEqual(
            GhosttyPaneScrollGeometry.position(for: state),
            GhosttyPaneScrollPosition(row: 80, cellOffset: 0)
        )
    }

    func testPaneScrollPositionUsesToleranceForDuplicateScrollSubmissions() {
        let position = GhosttyPaneScrollPosition(row: 12, cellOffset: 0.5)

        XCTAssertTrue(position.approximatelyEquals(GhosttyPaneScrollPosition(row: 12, cellOffset: 0.500_000_5)))
        XCTAssertFalse(position.approximatelyEquals(GhosttyPaneScrollPosition(row: 12, cellOffset: 0.500_002)))
        XCTAssertFalse(position.approximatelyEquals(GhosttyPaneScrollPosition(row: 13, cellOffset: 0.5)))
    }

    func testPaneScrollGeometryMapsUIKitOffsetToFractionalPosition() {
        let state = GhosttySurfaceScrollState(
            total: 100,
            offset: 0,
            len: 20,
            cellOffset: 0
        )

        XCTAssertEqual(
            GhosttyPaneScrollGeometry.position(
                forContentOffsetY: 125,
                cellHeight: 10,
                state: state,
                maxContentOffsetY: 800
            ),
            GhosttyPaneScrollPosition(row: 12, cellOffset: 0.5)
        )
    }

    func testPaneScrollGeometryClampsBottomToAlignedRow() {
        let state = GhosttySurfaceScrollState(
            total: 100,
            offset: 0,
            len: 20,
            cellOffset: 0
        )

        XCTAssertEqual(
            GhosttyPaneScrollGeometry.position(
                forContentOffsetY: 900,
                cellHeight: 10,
                state: state,
                maxContentOffsetY: 800
            ),
            GhosttyPaneScrollPosition(row: 80, cellOffset: 0)
        )
    }
}

/// A press on a path or address lights up and ticks only for a deliberate touch on a pane at rest.
final class GhosttySurfacePressFeedbackTests: XCTestCase {
    func testAPressThatRestsOnATargetLightsUpOnce() {
        var press = GhosttySurfacePressFeedback()
        XCTAssertTrue(press.touchDown(at: CGPoint(x: 50, y: 50), scrolling: false))
        XCTAssertFalse(press.isLit, "nothing lights up at touch-down")
        XCTAssertFalse(press.moved(to: CGPoint(x: 53, y: 54)))
        XCTAssertTrue(press.light(scrolling: false))
        XCTAssertTrue(press.isLit)
        XCTAssertFalse(press.light(scrolling: false), "the lift after it lit up doesn't tick again")
    }

    func testATouchWhileTheTerminalScrollsNeverLightsUp() {
        var press = GhosttySurfacePressFeedback()
        XCTAssertFalse(press.touchDown(at: CGPoint(x: 50, y: 50), scrolling: true))
        XCTAssertFalse(press.light(scrolling: false))
        XCTAssertFalse(press.isLit)
    }

    func testATouchThatBecomesASwipeNeverLightsUp() {
        var press = GhosttySurfacePressFeedback()
        XCTAssertTrue(press.touchDown(at: CGPoint(x: 50, y: 50), scrolling: false))
        XCTAssertTrue(press.moved(to: CGPoint(x: 50, y: 20)), "a swipe ends the press")
        XCTAssertFalse(press.light(scrolling: false))
        XCTAssertFalse(press.isLit)
    }

    func testAPressThatTheTerminalStartsScrollingUnderNeverLightsUp() {
        var press = GhosttySurfacePressFeedback()
        XCTAssertTrue(press.touchDown(at: CGPoint(x: 50, y: 50), scrolling: false))
        XCTAssertFalse(press.light(scrolling: true))
        XCTAssertFalse(press.light(scrolling: false), "the scroll took the press for good")
    }

    func testATouchJustAfterAScrollStopsIsPartOfIt() {
        XCTAssertFalse(GhosttySurfacePressFeedback.isJustStopped(nil, now: 10))
        XCTAssertTrue(GhosttySurfacePressFeedback.isJustStopped(10, now: 10.1))
        XCTAssertFalse(GhosttySurfacePressFeedback.isJustStopped(10, now: 10.3))
    }

    /// A pane at rest takes a press; a pane whose history is being dragged doesn't.
    @MainActor
    func testAPaneAtRestIsNotScrolling() {
        let container = GhosttyPaneScrollContainerView(frame: CGRect(x: 0, y: 0, width: 440, height: 512))
        XCTAssertFalse(container.isScrolling())
    }
}
