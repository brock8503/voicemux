import CoreGraphics
import XCTest
@testable import VoiceMux

final class GhosttyKeyboardCursorTrackpadTests: XCTestCase {
    private typealias Trackpad = GhosttyKeyboardCursorTrackpad
    private typealias Metrics = GhosttyKeyboardCursorTrackpad.Metrics

    private let hold = CGPoint(x: 200, y: 300)

    // MARK: Following the thumb

    func testNothingIsSentBeforeTheAxisIsChosen() {
        var trackpad = Trackpad(at: hold)

        XCTAssertEqual(trackpad.move(to: point(down: 5)).arrows, 0)
        XCTAssertFalse(trackpad.hasMoved)
    }

    func testOneArrowGoesPerRowOfTravelHoweverTheTravelIsSliced() {
        var trackpad = Trackpad(at: hold)
        var arrows = 0
        for y in stride(from: 3, through: 80, by: 3) {
            arrows += trackpad.move(to: point(down: CGFloat(y))).arrows
        }

        XCTAssertEqual(arrows, Int(78 / Metrics.rowTravel))
        XCTAssertEqual(trackpad.direction, .down)
        XCTAssertEqual(trackpad.progress, 1)
    }

    func testSidewaysTravelCountsColumns() {
        var trackpad = Trackpad(at: hold)

        let step = trackpad.move(to: point(right: 24))

        XCTAssertEqual(step.direction, .right)
        XCTAssertEqual(step.arrows, 3)
        XCTAssertEqual(Int(24 / Metrics.columnTravel), 3)
    }

    func testTurningBackStartsANewRunFromTheTurn() {
        var trackpad = Trackpad(at: hold)
        XCTAssertEqual(trackpad.move(to: point(down: 48)).arrows, 3)

        // Coming back less than the turn-back distance keeps the run going the same way.
        XCTAssertEqual(trackpad.move(to: point(down: 41)).arrows, 0)
        XCTAssertEqual(trackpad.direction, .down)

        let turn = trackpad.move(to: point(down: 39))
        XCTAssertEqual(turn.direction, .up)
        XCTAssertEqual(turn.arrows, 0)
        // Counted from the turning point, 48: one row back is one arrow up.
        XCTAssertEqual(trackpad.move(to: point(down: 32)), .init(direction: .up, arrows: 1))
    }

    func testATurnOntoTheOtherAxisCountsTheTravelThatShowedIt() {
        // Down two rows, then 40 pt sideways: as many small moves, and as one, four arrows at most.
        var finely = Trackpad(at: hold)
        XCTAssertEqual(finely.move(to: point(down: 32)).arrows, 2)
        var sideways = 0
        for x in stride(from: 4, through: 40, by: 4) {
            sideways += finely.move(to: CGPoint(x: hold.x + CGFloat(x), y: hold.y + 32)).arrows
        }
        var coarsely = Trackpad(at: hold)
        _ = coarsely.move(to: point(down: 32))
        let atOnce = coarsely.move(to: CGPoint(x: hold.x + 40, y: hold.y + 32)).arrows

        XCTAssertEqual(finely.direction, .right)
        XCTAssertEqual(sideways, min(Metrics.arrowsPerRun, Int(40 / Metrics.columnTravel)))
        XCTAssertEqual(atOnce, sideways)
    }

    func testATurnBackOntoTheVerticalAxisCountsTheTravelThatShowedIt() {
        // Right three columns, then 64 pt down: as many small moves, and as one.
        var finely = Trackpad(at: hold)
        _ = finely.move(to: point(right: 24))
        var down = 0
        for y in stride(from: 4, through: 64, by: 4) {
            down += finely.move(to: CGPoint(x: hold.x + 24, y: hold.y + CGFloat(y))).arrows
        }
        var coarsely = Trackpad(at: hold)
        _ = coarsely.move(to: point(right: 24))
        let atOnce = coarsely.move(to: CGPoint(x: hold.x + 24, y: hold.y + 64)).arrows

        XCTAssertEqual(finely.direction, .down)
        XCTAssertEqual(down, 4)
        XCTAssertEqual(atOnce, down)
    }

    // MARK: Four at most, never repeating

    /// However far the thumb goes, or however long it's held there, a run sends four arrows: one per row or column
    /// of travel, and nothing timed.
    func testHoldingOrTravellingFurtherNeverSendsAFifthArrow() {
        var trackpad = Trackpad(at: hold)
        var arrows = 0
        for y in stride(from: 3, through: 300, by: 3) {
            arrows += trackpad.move(to: point(down: CGFloat(y))).arrows
        }
        XCTAssertEqual(arrows, Metrics.arrowsPerRun)
        XCTAssertEqual(trackpad.progress, 1)
        XCTAssertEqual(trackpad.move(to: point(down: 300)).arrows, 0)

        var sideways = Trackpad(at: hold)
        XCTAssertEqual(sideways.move(to: point(right: 400)).arrows, Metrics.arrowsPerRun)
        XCTAssertEqual(sideways.move(to: point(right: 600)).arrows, 0)
    }

    /// Four one way, then turning back steps precisely from the turn: four the other way, and no more.
    func testFourOneWayThenTurningBackFourTheOther() {
        var trackpad = Trackpad(at: hold)
        XCTAssertEqual(trackpad.move(to: point(down: 64)).arrows, 4)
        XCTAssertEqual(trackpad.move(to: point(down: 200)).arrows, 0)

        // Back from the furthest point, 200: one row up is one arrow up.
        let turn = trackpad.move(to: point(down: 200 - Metrics.turnBack - 1))
        XCTAssertEqual(turn.direction, .up)
        XCTAssertEqual(turn.arrows, 0)
        XCTAssertEqual(trackpad.move(to: point(down: 200 - Metrics.rowTravel)).arrows, 1)
        XCTAssertEqual(trackpad.move(to: point(down: 200 - 4 * Metrics.rowTravel)).arrows, 3)
        XCTAssertEqual(trackpad.move(to: point(down: -100)).arrows, 0, "a fifth arrow up")
        XCTAssertEqual(trackpad.direction, .up)
    }

    /// The stick fills a quarter per arrow of the run.
    func testProgressStepsAQuarterPerArrow() {
        var trackpad = Trackpad(at: hold)
        _ = trackpad.move(to: point(down: 16))
        XCTAssertEqual(trackpad.progress, 0.25)
        _ = trackpad.move(to: point(down: 40))
        XCTAssertEqual(trackpad.progress, 0.5)
    }

    // MARK: Driver

    @MainActor
    func testTheDriverSendsByTravelAndShowsTheRun() {
        let recorder = Recorder()
        let driver = recorder.driver()
        let owner = NSObject()
        driver.begin(owner: owner, at: hold, source: .terminal, sendKeyEvent: recorder.send)

        driver.update(owner: owner, at: point(down: 32), now: 1)

        XCTAssertEqual(recorder.keys, [.arrowDown, .arrowDown])
        XCTAssertEqual(driver.feedback.state.anchor, .thumb(hold))
        XCTAssertEqual(driver.feedback.state.direction, .down)
        XCTAssertEqual(driver.feedback.state.arrowsSent, 2)
        XCTAssertEqual(recorder.haptics, [.holdStarted, .arrowSent])
    }

    /// A hold that goes far, and stays, sends four arrows and no haptic beyond theirs; turning back sends four the
    /// other way.
    @MainActor
    func testTheDriverSendsFourAndNoMoreThenFourBack() {
        let recorder = Recorder()
        let driver = recorder.driver()
        let owner = NSObject()
        driver.begin(owner: owner, at: hold, source: .terminal, sendKeyEvent: recorder.send)
        driver.update(owner: owner, at: point(down: 200), now: 1)
        driver.update(owner: owner, at: point(down: 260), now: 5)
        XCTAssertEqual(recorder.keys, Array(repeating: .arrowDown, count: 4))
        XCTAssertEqual(driver.feedback.state.progress, 1)
        XCTAssertEqual(Set(recorder.haptics), [.holdStarted, .arrowSent])

        driver.update(owner: owner, at: point(down: 0), now: 6)
        XCTAssertEqual(recorder.keys, Array(repeating: .arrowDown, count: 4) + Array(repeating: .arrowUp, count: 4))
        XCTAssertEqual(driver.feedback.state.direction, .up)
    }

    @MainActor
    func testAHoldLetGoInPlaceIsStationary() {
        let recorder = Recorder()
        let driver = recorder.driver()
        let owner = NSObject()
        driver.begin(owner: owner, at: hold, source: .terminal, sendKeyEvent: recorder.send)

        XCTAssertEqual(driver.end(owner: owner), .stationary)
        XCTAssertEqual(driver.feedback.state, .hidden)
        XCTAssertFalse(driver.canRegrip(owner: owner))
    }

    @MainActor
    func testATerminalDragCarriesOnFromATouchInsideTheRegripWindow() {
        let recorder = Recorder()
        let driver = recorder.driver()
        let owner = NSObject()
        driver.begin(owner: owner, at: hold, source: .terminal, sendKeyEvent: recorder.send)
        driver.update(owner: owner, at: point(down: 64), now: 1)

        XCTAssertEqual(driver.end(owner: owner, now: 2), .steered)
        XCTAssertEqual(driver.feedback.state.fadeOut, GhosttyKeyboardCursorTrackpadDriver.regripWindow)
        XCTAssertTrue(driver.canRegrip(owner: owner, at: 2.9))
        XCTAssertFalse(driver.canRegrip(owner: owner, at: 3.01))
        XCTAssertFalse(driver.canRegrip(owner: NSObject(), at: 2.5))

        let regrip = CGPoint(x: 120, y: 200)
        driver.regrip(owner: owner, at: regrip, now: 2.5)
        driver.update(owner: owner, at: CGPoint(x: 120, y: 216), now: 2.6)

        XCTAssertEqual(recorder.keys.count, 5)
        XCTAssertEqual(driver.feedback.state.anchor, .thumb(hold))
        XCTAssertNil(driver.feedback.state.fadeOut)
        XCTAssertEqual(recorder.haptics.filter { $0 == .holdStarted }.count, 1)
    }

    @MainActor
    func testATapInsideTheRegripWindowEndsItAndSendsNothing() {
        let recorder = Recorder()
        let driver = recorder.driver()
        let owner = NSObject()
        driver.begin(owner: owner, at: hold, source: .terminal, sendKeyEvent: recorder.send)
        driver.update(owner: owner, at: point(down: 16), now: 1)
        driver.end(owner: owner, now: 2)

        driver.regrip(owner: owner, at: hold, now: 2.2)
        driver.update(owner: owner, at: point(down: 3), now: 2.3)

        XCTAssertEqual(driver.end(owner: owner, now: 2.4), .endedRegrip)
        XCTAssertEqual(recorder.keys.count, 1)
        XCTAssertEqual(driver.feedback.state, .hidden)
        XCTAssertFalse(driver.canRegrip(owner: owner, at: 2.5))
    }

    @MainActor
    func testASpaceBarDragHasNoRegripWindow() {
        let recorder = Recorder()
        let driver = recorder.driver()
        let owner = NSObject()
        driver.begin(owner: owner, at: hold, source: .spaceBar, sendKeyEvent: recorder.send)
        XCTAssertEqual(driver.feedback.state.anchor, .keyboard)
        driver.update(owner: owner, at: point(right: 20), now: 1)

        XCTAssertEqual(driver.end(owner: owner, now: 2), .steered)
        XCTAssertEqual(driver.feedback.state, .hidden)
        XCTAssertFalse(driver.canRegrip(owner: owner, at: 2.1))
    }

    @MainActor
    func testTheDriverIgnoresAnotherOwner() {
        let recorder = Recorder()
        let driver = recorder.driver()
        let owner = NSObject()
        let other = NSObject()
        driver.begin(owner: owner, at: hold, source: .terminal, sendKeyEvent: recorder.send)

        driver.update(owner: other, at: point(down: 40), now: 1)

        XCTAssertTrue(recorder.keys.isEmpty)
        XCTAssertNil(driver.end(owner: other))
        XCTAssertFalse(driver.cancel(owner: other))
        XCTAssertTrue(driver.feedback.state.isVisible)
    }

    @MainActor
    func testARejectedArrowEndsTheGesture() {
        let recorder = Recorder()
        recorder.accepts = false
        let driver = recorder.driver()
        let owner = NSObject()
        driver.begin(owner: owner, at: hold, source: .terminal, sendKeyEvent: recorder.send)

        driver.update(owner: owner, at: point(down: 40), now: 1)
        driver.update(owner: owner, at: point(down: 80), now: 1.1)

        XCTAssertEqual(recorder.keys.count, 1)
        XCTAssertEqual(driver.feedback.state, .hidden)
        XCTAssertNil(driver.end(owner: owner))
    }

    @MainActor
    func testArrowHapticsAreSpacedOut() {
        let recorder = Recorder()
        let driver = recorder.driver()
        let owner = NSObject()
        driver.begin(owner: owner, at: hold, source: .terminal, sendKeyEvent: recorder.send)

        driver.update(owner: owner, at: point(down: 64), now: 1)

        XCTAssertEqual(recorder.keys.count, 4)
        XCTAssertEqual(recorder.haptics, [.holdStarted, .arrowSent])
    }

    // MARK: Stick placement

    private typealias Stick = GhosttyKeyboardCursorTrackpadStick

    func testTheStickSitsAboveTheThumbTowardTheMiddle() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 700)

        XCTAssertEqual(Stick.center(for: .thumb(CGPoint(x: 300, y: 400)), windowOrigin: .zero, in: bounds), CGPoint(x: 240, y: 336))
        XCTAssertEqual(Stick.center(for: .thumb(CGPoint(x: 80, y: 400)), windowOrigin: .zero, in: bounds), CGPoint(x: 140, y: 336))
    }

    func testTheStickSitsBesideTheThumbWhereThereIsNoRoomAbove() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 700)

        XCTAssertEqual(Stick.center(for: .thumb(CGPoint(x: 300, y: 80)), windowOrigin: .zero, in: bounds), CGPoint(x: 216, y: 72))
    }

    func testTheStickUsesTheTerminalAreasOwnCoordinates() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 700)

        XCTAssertEqual(
            Stick.center(for: .thumb(CGPoint(x: 300, y: 459)), windowOrigin: CGPoint(x: 0, y: 59), in: bounds),
            CGPoint(x: 240, y: 336)
        )
    }

    func testASpaceBarHoldCentresTheStickAboveTheKeyboard() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 500)

        XCTAssertEqual(Stick.center(for: .keyboard, windowOrigin: .zero, in: bounds), CGPoint(x: 200, y: 456))
    }

    // MARK: Helpers

    private func point(down distance: CGFloat) -> CGPoint {
        CGPoint(x: hold.x, y: hold.y + distance)
    }

    private func point(right distance: CGFloat) -> CGPoint {
        CGPoint(x: hold.x + distance, y: hold.y)
    }

    @MainActor
    private final class Recorder {
        var keys: [GhosttySurfaceKeyEvent.KeyCode] = []
        var haptics: [GhosttyKeyboardCursorTrackpadDriver.HapticCue] = []
        var accepts = true

        func driver() -> GhosttyKeyboardCursorTrackpadDriver {
            GhosttyKeyboardCursorTrackpadDriver(playHaptic: { [weak self] in self?.haptics.append($0) })
        }

        func send(_ event: GhosttySurfaceKeyEvent) -> Bool {
            keys.append(event.keyCode)
            return accepts
        }
    }
}
