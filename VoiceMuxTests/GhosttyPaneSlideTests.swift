import UIKit
import XCTest

@testable import VoiceMux

/// The slide that keeps the cursor above whatever covers the pane's foot (the keyboard, the composer, the agent's
/// bar). The pane here is 800 pt tall with 20 pt rows; a 300 pt cover leaves 500 pt in view.
final class GhosttyPaneSlideTests: XCTestCase {
    private let cell: CGFloat = 20
    private let height: CGFloat = 800

    private func slide(content: CGFloat?, cursor: CGFloat?, cover: CGFloat = 300) -> CGFloat {
        GhosttyPaneScrollGeometry.slide(
            contentBottom: content, cursorBottom: cursor, cover: cover, visibleHeight: height, cellHeight: cell
        )
    }

    private func rows(cursor: CGFloat?, content: CGFloat?) -> GhosttyFrameRows {
        GhosttyFrameRows(cursorTop: cursor.map { $0 - cell }, cursorBottom: cursor, contentBottom: content)
    }

    // MARK: slide

    func testACursorAboveTheCoverNeedsNoSlide() {
        XCTAssertEqual(slide(content: 300, cursor: 300), 0)
        // The row below the cursor is in view too: its bottom meets the cover's top.
        XCTAssertEqual(slide(content: 480, cursor: 480), 0)
    }

    func testACursorUnderTheKeyboardSlidesTheRowsItNeeds() {
        // The cursor ends 100 pt under the cover's top; with the row below it, 6 rows.
        XCTAssertEqual(slide(content: 600, cursor: 600), 120)
        // Part of a row rounds up to a whole one.
        XCTAssertEqual(slide(content: 610, cursor: 610), 140)
        // What is drawn below the cursor (a footer) comes into view with it.
        XCTAssertEqual(slide(content: 640, cursor: 600), 160)
        // Nothing drawn but the cursor.
        XCTAssertEqual(slide(content: nil, cursor: 600), 120)
    }

    func testACursorBelowTheWholeVisibleHeightSlidesTheCoversRows() {
        XCTAssertEqual(slide(content: 900, cursor: 900), 300)
        // Never more than the cover rounded up to whole rows, so a 310 pt cover slides 16 rows.
        XCTAssertEqual(slide(content: 900, cursor: 900, cover: 310), 320)
        // A cursor on the pane's last row comes clear of the cover; there is no row below it to show.
        XCTAssertEqual(slide(content: 800, cursor: 800, cover: 310), 320)
    }

    func testNoCoverOrBadInputNeedsNoSlide() {
        XCTAssertEqual(slide(content: 900, cursor: 900, cover: 0), 0)
        XCTAssertEqual(slide(content: nil, cursor: nil), 0)
        XCTAssertEqual(
            GhosttyPaneScrollGeometry.slide(
                contentBottom: 600, cursorBottom: 600, cover: 300, visibleHeight: height, cellHeight: 0
            ),
            0
        )
        XCTAssertEqual(slide(content: .nan, cursor: 600), 120)
    }

    // MARK: Hysteresis

    func testTheSlideGrowsWhileTheCursorIsUnderTheCover() {
        var pane = GhosttyPaneSlide()
        XCTAssertTrue(pane.update(rows: rows(cursor: 600, content: 640), cover: 300, visibleHeight: height, cellHeight: cell))
        XCTAssertEqual(pane.offset, 160)
        // Output carries on at the bottom: the cursor moves down a row and the slide follows it.
        pane.update(rows: rows(cursor: 620, content: 660), cover: 300, visibleHeight: height, cellHeight: cell)
        XCTAssertEqual(pane.offset, 180)
    }

    /// A screen that fills the pane with its cursor parked high (a full-screen program) keeps its top rows in view.
    func testTheSlideDoesNotGrowForACursorAboveTheCover() {
        var pane = GhosttyPaneSlide()
        XCTAssertFalse(pane.update(rows: rows(cursor: 300, content: 800), cover: 300, visibleHeight: height, cellHeight: cell))
        XCTAssertEqual(pane.offset, 0)
    }

    /// A program that hides the terminal's cursor and draws its own (an input row with a mode and status row under
    /// it): its frames show no cursor, so its lowest drawn row stands in for one, and what it draws at the bottom
    /// comes clear of the cover as a cursor's rows would.
    func testAProgramThatDrawsItsOwnCursorSlidesItsLowestDrawnRowClear() {
        var pane = GhosttyPaneSlide()
        XCTAssertTrue(pane.update(rows: rows(cursor: nil, content: 640), cover: 300, visibleHeight: height, cellHeight: cell))
        XCTAssertEqual(pane.offset, 160)
        // Filling the pane, it slides the whole cover.
        pane.update(rows: rows(cursor: nil, content: 800), cover: 300, visibleHeight: height, cellHeight: cell)
        XCTAssertEqual(pane.offset, 300)
        // Drawn above the cover, it needs none.
        var short = GhosttyPaneSlide()
        XCTAssertFalse(short.update(rows: rows(cursor: nil, content: 300), cover: 300, visibleHeight: height, cellHeight: cell))
        XCTAssertEqual(short.offset, 0)
    }

    /// The program shows its cursor again mid-slide, on its input row or parked higher up: the slide stays where
    /// it was rather than jumping down and back.
    func testACursorShownAgainMidSlideLeavesTheSlide() {
        var pane = GhosttyPaneSlide()
        pane.update(rows: rows(cursor: nil, content: 640), cover: 300, visibleHeight: height, cellHeight: cell)
        XCTAssertEqual(pane.offset, 160)
        XCTAssertFalse(pane.update(rows: rows(cursor: 600, content: 640), cover: 300, visibleHeight: height, cellHeight: cell))
        XCTAssertEqual(pane.offset, 160)
        XCTAssertFalse(pane.update(rows: rows(cursor: 300, content: 640), cover: 300, visibleHeight: height, cellHeight: cell))
        XCTAssertEqual(pane.offset, 160)
        // And hidden again.
        XCTAssertFalse(pane.update(rows: rows(cursor: nil, content: 640), cover: 300, visibleHeight: height, cellHeight: cell))
        XCTAssertEqual(pane.offset, 160)
    }

    func testAShrinkingCoverShrinksTheSlide() {
        var pane = GhosttyPaneSlide()
        pane.update(rows: rows(cursor: 780, content: 780), cover: 300, visibleHeight: height, cellHeight: cell)
        XCTAssertEqual(pane.offset, 300)
        // The keyboard goes and the composer stays: three and a half rows of cover are left, four whole ones.
        XCTAssertTrue(pane.update(rows: rows(cursor: 780, content: 780), cover: 70, visibleHeight: height, cellHeight: cell))
        XCTAssertEqual(pane.offset, 80)
        // A cover that shrinks clear of the cursor's rows leaves no slide at all.
        pane.update(rows: rows(cursor: 600, content: 600), cover: 300, visibleHeight: height, cellHeight: cell)
        XCTAssertEqual(pane.offset, 120)
        XCTAssertTrue(pane.update(rows: rows(cursor: 600, content: 600), cover: 60, visibleHeight: height, cellHeight: cell))
        XCTAssertEqual(pane.offset, 0)
        pane.update(rows: rows(cursor: 780, content: 780), cover: 300, visibleHeight: height, cellHeight: cell)
        XCTAssertTrue(pane.update(rows: rows(cursor: 780, content: 780), cover: 0, visibleHeight: height, cellHeight: cell))
        XCTAssertEqual(pane.offset, 0)
    }

    /// Ink erases its footer and draws it again within a frame: the slide stays where it was.
    func testAFootersMomentaryEraseLeavesTheSlide() {
        var pane = GhosttyPaneSlide()
        pane.update(rows: rows(cursor: 600, content: 640), cover: 300, visibleHeight: height, cellHeight: cell)
        XCTAssertEqual(pane.offset, 160)
        XCTAssertFalse(pane.update(rows: rows(cursor: 560, content: 560), cover: 300, visibleHeight: height, cellHeight: cell))
        XCTAssertEqual(pane.offset, 160)
        // Mid-erase with the cursor hidden.
        pane.update(rows: rows(cursor: nil, content: 200), cover: 300, visibleHeight: height, cellHeight: cell)
        XCTAssertEqual(pane.offset, 160)
        // Nothing drawn at all for a frame.
        pane.update(rows: rows(cursor: nil, content: nil), cover: 300, visibleHeight: height, cellHeight: cell)
        XCTAssertEqual(pane.offset, 160)
        pane.update(rows: rows(cursor: 600, content: 640), cover: 300, visibleHeight: height, cellHeight: cell)
        XCTAssertEqual(pane.offset, 160)
    }

    /// Ink erasing a region taller than the cover: for a frame the cursor and everything drawn end above the
    /// cover, yet the screen doesn't jump down and back up.
    func testATallEraseWithTheCursorAboveTheCoverLeavesTheSlide() {
        var pane = GhosttyPaneSlide()
        pane.update(rows: rows(cursor: 600, content: 640), cover: 300, visibleHeight: height, cellHeight: cell)
        XCTAssertEqual(pane.offset, 160)
        XCTAssertFalse(pane.update(rows: rows(cursor: 300, content: 300), cover: 300, visibleHeight: height, cellHeight: cell))
        XCTAssertEqual(pane.offset, 160)
        pane.update(rows: rows(cursor: 600, content: 640), cover: 300, visibleHeight: height, cellHeight: cell)
        XCTAssertEqual(pane.offset, 160)
    }

    /// A cleared pane, its prompt back in the top rows, needs no slide.
    func testAClearedPaneDropsTheSlide() {
        var pane = GhosttyPaneSlide()
        pane.update(rows: rows(cursor: 600, content: 640), cover: 300, visibleHeight: height, cellHeight: cell)
        XCTAssertTrue(pane.update(rows: rows(cursor: 20, content: 20), cover: 300, visibleHeight: height, cellHeight: cell))
        XCTAssertEqual(pane.offset, 0)
        pane.update(rows: rows(cursor: 600, content: 640), cover: 300, visibleHeight: height, cellHeight: cell)
        XCTAssertEqual(pane.offset, 160)
        // The prompt on the second row, after a banner line.
        XCTAssertTrue(pane.update(rows: rows(cursor: 40, content: 40), cover: 300, visibleHeight: height, cellHeight: cell))
        XCTAssertEqual(pane.offset, 0)
        // A program drawing its own cursor clears to its top row.
        pane.update(rows: rows(cursor: nil, content: 640), cover: 300, visibleHeight: height, cellHeight: cell)
        XCTAssertEqual(pane.offset, 160)
        XCTAssertTrue(pane.update(rows: rows(cursor: nil, content: 20), cover: 300, visibleHeight: height, cellHeight: cell))
        XCTAssertEqual(pane.offset, 0)
    }

    /// A full-screen program (vim) draws to the bottom whatever its cursor does. After `G` the slide follows the
    /// cursor down; after `gg` the cursor's row is back at the top and the slide never lifts it out of view.
    func testTheSlideNeverLiftsTheCursorAboveTheTop() {
        var pane = GhosttyPaneSlide()
        pane.update(rows: rows(cursor: 780, content: 800), cover: 300, visibleHeight: height, cellHeight: cell)
        XCTAssertEqual(pane.offset, 300)
        XCTAssertTrue(pane.update(rows: rows(cursor: 20, content: 800), cover: 300, visibleHeight: height, cellHeight: cell))
        XCTAssertEqual(pane.offset, 0)
        pane.update(rows: rows(cursor: 780, content: 800), cover: 300, visibleHeight: height, cellHeight: cell)
        XCTAssertEqual(pane.offset, 300)
        // On a middle row the slide keeps that row at the top.
        pane.update(rows: rows(cursor: 120, content: 800), cover: 300, visibleHeight: height, cellHeight: cell)
        XCTAssertEqual(pane.offset, 100)
    }

    /// A top pane's first rows lie under the top bars; the cursor's row stays below them.
    func testTheSlideKeepsTheCursorBelowTheTopBars() {
        var pane = GhosttyPaneSlide()
        pane.update(
            rows: rows(cursor: 780, content: 800), cover: 300, visibleHeight: height, hiddenTop: 60, cellHeight: cell
        )
        XCTAssertEqual(pane.offset, 300)
        pane.update(
            rows: rows(cursor: 200, content: 800), cover: 300, visibleHeight: height, hiddenTop: 60, cellHeight: cell
        )
        XCTAssertEqual(pane.offset, 120)
    }

    /// Without a frame (the pane scrolled up into its history, whose frames say nothing of the bottom) the slide
    /// neither grows nor shrinks, but a smaller cover still caps it.
    func testWithoutAFrameOnlyTheCoverCapsTheSlide() {
        var pane = GhosttyPaneSlide()
        pane.update(rows: rows(cursor: 600, content: 640), cover: 300, visibleHeight: height, cellHeight: cell)
        XCTAssertFalse(pane.update(rows: nil, cover: 300, visibleHeight: height, cellHeight: cell))
        XCTAssertEqual(pane.offset, 160)
        pane.update(rows: nil, cover: 100, visibleHeight: height, cellHeight: cell)
        XCTAssertEqual(pane.offset, 100)
        // So a pane scrolled up with no slide doesn't start one, whatever its program draws at the bottom.
        var scrolledUp = GhosttyPaneSlide()
        XCTAssertFalse(scrolledUp.update(rows: nil, cover: 300, visibleHeight: height, cellHeight: cell))
        XCTAssertEqual(scrolledUp.offset, 0)
    }

    // MARK: Each pane's cover

    /// The viewport's terminal ends at 700 (the toolbar row's top) and the keyboard covers 300 pt above it.
    func testEachPaneWorksOutItsOwnCover() {
        func cover(_ frame: CGRect) -> (cover: CGFloat, visibleHeight: CGFloat, hiddenTop: CGFloat) {
            GhosttyPaneScrollGeometry.paneCover(paneFrame: frame, terminalTop: 0, terminalBottom: 700, cover: 300)
        }
        // A bottom pane drawing 80 pt under the toolbar: only its rows above the toolbar count.
        let bottom = cover(CGRect(x: 0, y: 350, width: 400, height: 430))
        XCTAssertEqual(bottom.cover, 300)
        XCTAssertEqual(bottom.visibleHeight, 350)
        // A pane that ends inside the cover.
        let middle = cover(CGRect(x: 0, y: 100, width: 400, height: 350))
        XCTAssertEqual(middle.cover, 50)
        XCTAssertEqual(middle.visibleHeight, 350)
        // A pane that ends above it slides nothing. Its first 40 pt are under the top bars.
        let top = cover(CGRect(x: 0, y: -40, width: 400, height: 380))
        XCTAssertEqual(top.cover, 0)
        XCTAssertEqual(top.hiddenTop, 40)
        XCTAssertEqual(middle.hiddenTop, 0)
        // A cover taller than the pane covers all of it, no more.
        XCTAssertEqual(
            GhosttyPaneScrollGeometry.paneCover(
                paneFrame: CGRect(x: 0, y: 500, width: 400, height: 280), terminalTop: 0, terminalBottom: 700, cover: 400
            ).cover,
            200
        )
        // Only the toolbar: nothing covered.
        XCTAssertEqual(
            GhosttyPaneScrollGeometry.paneCover(
                paneFrame: CGRect(x: 0, y: 350, width: 400, height: 430), terminalTop: 0, terminalBottom: 700, cover: 0
            ).cover,
            0
        )
    }

    // MARK: Scrolling with a slide

    /// At the bottom the scroll view rests past its content by the slide, which lifts the surface by all of it.
    /// Scrolling up first brings the slid rows down; in the history the surface sits where the user put it.
    func testTheSurfaceRisesOnlyInTheSlidesRoom() {
        func lift(_ offset: CGFloat) -> CGFloat {
            GhosttyPaneScrollGeometry.surfaceLift(contentOffsetY: offset, maxContentOffsetY: 1997, slide: 60)
        }
        XCTAssertEqual(lift(2057), 60)
        XCTAssertEqual(lift(2017), 20)
        XCTAssertEqual(lift(1997), 0)
        XCTAssertEqual(lift(400), 0)
        // A bounce past the slide's room doesn't lift it further.
        XCTAssertEqual(lift(2100), 60)
        XCTAssertEqual(
            GhosttyPaneScrollGeometry.surfaceLift(contentOffsetY: 2057, maxContentOffsetY: 1997, slide: 0), 0
        )
    }

    /// The held redraw frame and the recovery picture stand in for the surface, so they rise with it.
    func testThePicturesStandingInForTheSurfaceRiseWithIt() {
        let size = CGSize(width: 400, height: 800)
        XCTAssertEqual(
            GhosttyPaneScrollGeometry.surfaceFrameInPane(viewportSize: size, lift: 60),
            CGRect(x: 0, y: -60, width: 400, height: 800)
        )
        XCTAssertEqual(
            GhosttyPaneScrollGeometry.surfaceFrameInPane(viewportSize: size, lift: 0),
            CGRect(origin: .zero, size: size)
        )
        XCTAssertEqual(
            GhosttyPaneScrollGeometry.surfaceFrameInPane(viewportSize: size, lift: .nan),
            CGRect(origin: .zero, size: size)
        )
    }

    // MARK: Resting with a slide

    /// Below the bottom the slide leaves room to scroll through the rows it lifted off the pane's top, and a scroll
    /// that ends in it, or within half a row above it, rests there on whole rows up from the slid bottom, however few:
    /// a user's small scroll up with the keyboard up stays. Within half a row of the slid bottom it rests with the
    /// whole slide. Further up it rests on a whole row of the history.
    func testAScrollThatEndsInTheSlideRestsOnItsRows() {
        func rest(_ target: CGFloat) -> CGFloat {
            GhosttyPaneScrollGeometry.restingContentOffsetY(
                target: target, cellHeight: 20, maxContentOffsetY: 1997, slide: 60
            )
        }
        for target: CGFloat in [3000, 2057, 2050] {
            XCTAssertEqual(rest(target), 2057, "a rest at \(target)")
        }
        for target: CGFloat in [2040, 2030] {
            XCTAssertEqual(rest(target), 2037, "a rest at \(target) isn't a row up from the slid bottom")
        }
        XCTAssertEqual(rest(2010), 2017, "a rest two rows up from the slid bottom")
        for target: CGFloat in [2000, 1997, 1990, 1988] {
            XCTAssertEqual(rest(target), 1997, "a rest at \(target) isn't the whole slide's rows up")
        }
        XCTAssertEqual(rest(1986), 1980)
        XCTAssertEqual(rest(1503), 1500)
        // A pane with no history: the slide's rows the same way.
        func restWithNoHistory(_ target: CGFloat) -> CGFloat {
            GhosttyPaneScrollGeometry.restingContentOffsetY(target: target, cellHeight: 20, maxContentOffsetY: 0, slide: 60)
        }
        XCTAssertEqual(restWithNoHistory(55), 60)
        XCTAssertEqual(restWithNoHistory(35), 40)
        XCTAssertEqual(restWithNoHistory(0), 0)
        // With no slide (the keyboard down), within half a row of the end is the end.
        XCTAssertEqual(
            GhosttyPaneScrollGeometry.restingContentOffsetY(target: 1990, cellHeight: 20, maxContentOffsetY: 1997),
            1997
        )
        // Above the bottom, rows as without a slide.
        XCTAssertEqual(rest(103), 100)
    }

    // MARK: Following the keyboard

    /// A slide set while the keyboard moves takes what is left of its move, on its curve.
    func testASlideFollowsTheRestOfTheKeyboardsMove() throws {
        let move = GhosttyKeyboardAnimation(beganAt: 100, duration: 0.5, curve: 7)
        let timing = try XCTUnwrap(GhosttySlideTiming(keyboard: move, now: 100.2))
        XCTAssertEqual(timing.duration, 0.3, accuracy: 1e-9)
        XCTAssertTrue(timing.options.contains(UIView.AnimationOptions(rawValue: 7 << 16)))
        XCTAssertFalse(timing.options.contains(.beginFromCurrentState))
        XCTAssertTrue(timing.options.contains(.allowUserInteraction))

        let eased = try XCTUnwrap(GhosttySlideTiming(
            keyboard: GhosttyKeyboardAnimation(beganAt: 100, duration: 0.25, curve: 2), now: 100
        ))
        XCTAssertTrue(eased.options.contains(.curveEaseOut))
    }

    /// Once the keyboard has stopped, or all but stopped, the slide is set at once.
    func testASlideAfterTheKeyboardsMoveIsNotAnimated() {
        let move = GhosttyKeyboardAnimation(beganAt: 100, duration: 0.5, curve: 7)
        XCTAssertNil(GhosttySlideTiming(keyboard: move, now: 100.5))
        XCTAssertNil(GhosttySlideTiming(keyboard: move, now: 100.5 - GhosttySlideTiming.minimumDuration / 2))
        XCTAssertNil(GhosttySlideTiming(keyboard: move, now: 99))
        XCTAssertNil(GhosttySlideTiming(keyboard: GhosttyKeyboardAnimation(beganAt: 100, duration: 0, curve: 7), now: 100))
    }

    /// A curve that isn't one gives no curve bits, the default ease.
    func testANegativeCurveIsTheDefault() throws {
        let timing = try XCTUnwrap(GhosttySlideTiming(
            keyboard: GhosttyKeyboardAnimation(beganAt: 0, duration: 0.25, curve: -1), now: 0
        ))
        XCTAssertEqual(timing.options, [.allowUserInteraction])
    }
}
