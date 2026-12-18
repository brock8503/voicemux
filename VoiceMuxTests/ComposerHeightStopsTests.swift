import XCTest
@testable import VoiceMux

/// The terminal composer's height in portrait (user, 2026-12-17): it opens at one line and grows with its text
/// until it and the keyboard fill three quarters of the screen. A drag on the handle moves that limit smoothly
/// between three quarters and half; a drag that starts at half or lower hides the keyboard. New text pushes the
/// limit back up. With the keyboard hidden the composer stops at the screen's middle. Landscape keeps six lines.
final class ComposerHeightStopsTests: XCTestCase {
    /// An iPhone Pro Max in portrait.
    private let screen = CGSize(width: 440, height: 956)

    func testANewComposerMayGrowToThreeQuartersOfTheScreen() {
        XCTAssertEqual(GhosttyComposerHeightStops().share, 0.75)
    }

    func testWithTheKeyboardUpTheComposerAndTheKeyboardFillAtMostTheShare() {
        // 94 points of handle, padding and controls around the text; the keyboard's top at 620.
        let cap = GhosttyComposerHeightStops.textCap(screenHeight: 956, share: 0.75, barBottom: 620, chrome: 94)
        XCTAssertEqual(cap, 620 - 239 - 94)
    }

    func testWithTheKeyboardHiddenTheComposerStopsAtTheMiddleWhateverTheShare() {
        var stops = GhosttyComposerHeightStops()
        XCTAssertEqual(stops.capShare(isKeyboardVisible: false), 0.5)
        stops.share = 0.6
        XCTAssertEqual(stops.capShare(isKeyboardVisible: true), 0.6)
        XCTAssertEqual(stops.capShare(isKeyboardVisible: false), 0.5)
    }

    func testTheTextIsNeverHeldBelowItsIdleLine() {
        let cap = GhosttyComposerHeightStops.textCap(screenHeight: 667, share: 0.5, barBottom: 400, chrome: 94)
        XCTAssertEqual(cap, GhosttyComposerHeightLimit.idleTextHeight)
    }

    func testBeforeTheBarIsPlacedThereIsNoLimitToApply() {
        XCTAssertNil(GhosttyComposerHeightStops.textCap(screenHeight: 956, share: 0.75, barBottom: 0, chrome: 0))
    }

    func testOnlyPortraitHasStops() {
        XCTAssertTrue(GhosttyComposerHeightStops.applies(to: screen))
        XCTAssertFalse(GhosttyComposerHeightStops.applies(to: CGSize(width: 956, height: 440)))
    }

    func testADragDownFromThreeQuartersFollowsTheFinger() {
        var stops = GhosttyComposerHeightStops()
        XCTAssertEqual(stops.follow(downward: 95.6, shownShare: 0.75, screenHeight: 956), .resized)
        XCTAssertEqual(stops.share, 0.65, accuracy: 0.0001)
    }

    func testADragDownStopsAtHalfInsteadOfHidingTheKeyboard() {
        var stops = GhosttyComposerHeightStops()
        XCTAssertEqual(stops.follow(downward: 100, shownShare: 0.75, screenHeight: 956), .resized)
        XCTAssertEqual(stops.follow(downward: 600, shownShare: 0.65, screenHeight: 956), .resized)
        XCTAssertEqual(stops.share, 0.5)
    }

    func testTheNextDragDownFromHalfHidesTheKeyboard() {
        var stops = GhosttyComposerHeightStops()
        _ = stops.follow(downward: 600, shownShare: 0.75, screenHeight: 956)
        stops.endDrag()
        XCTAssertEqual(stops.follow(downward: 20, shownShare: 0.5, screenHeight: 956), .passedOn)
    }

    func testAShortComposerHidesTheKeyboardOnTheFirstDrag() {
        var stops = GhosttyComposerHeightStops()
        XCTAssertEqual(stops.follow(downward: 20, shownShare: 0.42, screenHeight: 956), .passedOn)
        XCTAssertEqual(stops.share, 0.75)
    }

    func testADragUpFollowsTheFingerBackToThreeQuartersAndNoFurther() {
        var stops = GhosttyComposerHeightStops()
        stops.share = 0.5
        XCTAssertEqual(stops.follow(downward: -95.6, shownShare: 0.5, screenHeight: 956), .resized)
        XCTAssertEqual(stops.share, 0.6, accuracy: 0.0001)
        XCTAssertEqual(stops.follow(downward: -900, shownShare: 0.6, screenHeight: 956), .resized)
        XCTAssertEqual(stops.share, 0.75)
    }

    func testNewTextPushesTheShareBackUpToThreeQuarters() {
        var stops = GhosttyComposerHeightStops()
        stops.share = 0.5
        stops.textGrew(by: 95.6, screenHeight: 956)
        XCTAssertEqual(stops.share, 0.6, accuracy: 0.0001)
        stops.textGrew(by: 900, screenHeight: 956)
        XCTAssertEqual(stops.share, 0.75)
    }

    func testShorterTextLeavesTheShareWhereItIs() {
        var stops = GhosttyComposerHeightStops()
        stops.share = 0.55
        stops.textGrew(by: -40, screenHeight: 956)
        XCTAssertEqual(stops.share, 0.55)
    }

    /// The agent's composer shares the bar but has no stops: its handle drag must still hide the keyboard (review-bf).
    @MainActor
    func testADisabledModelPassesEveryDragOnEvenWhenTall() {
        let model = GhosttyComposerHeightStopsModel()
        model.screenSize = CGSize(width: 402, height: 874)
        model.barFrame = CGRect(x: 0, y: 250, width: 402, height: 270)
        XCTAssertEqual(model.follow(downward: 40), .passedOn)
        model.isEnabled = true
        XCTAssertEqual(model.follow(downward: 40), .resized)
    }
}
