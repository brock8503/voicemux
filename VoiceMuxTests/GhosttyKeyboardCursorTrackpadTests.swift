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
        for y in stride(from: 3, through: 5.5 * Metrics.rowTravel, by: 3) {
            arrows += trackpad.move(to: point(down: y)).arrows
        }

        XCTAssertEqual(arrows, 4)
        XCTAssertEqual(trackpad.direction, .down)
        XCTAssertEqual(trackpad.progress, 1)
    }

    func testSidewaysTravelCountsColumns() {
        var trackpad = Trackpad(at: hold)

        let step = trackpad.move(to: point(right: 4.2 * Metrics.columnTravel))

        XCTAssertEqual(step.direction, .right)
        XCTAssertEqual(step.arrows, 3)
    }

    func testTurningBackStartsANewRunFromTheTurn() {
        var trackpad = Trackpad(at: hold)
        let peak = 4 * Metrics.rowTravel
        XCTAssertEqual(trackpad.move(to: point(down: peak)).arrows, 3)

        // Coming back less than the turn-back distance keeps the run going the same way.
        XCTAssertEqual(trackpad.move(to: point(down: peak - Metrics.turnBack + 1)).arrows, 0)
        XCTAssertEqual(trackpad.direction, .down)

        let turn = trackpad.move(to: point(down: peak - Metrics.turnBack - 1))
        XCTAssertEqual(turn.direction, .up)
        XCTAssertEqual(turn.arrows, 0)
        // Counted from the turning point: one step back is one arrow up.
        XCTAssertEqual(trackpad.move(to: point(down: peak - Metrics.rowTravel)), .init(direction: .up, arrows: 1))
    }

    func testATurnOntoTheOtherAxisCountsTheTravelThatShowedIt() {
        // Down two steps, then five steps sideways: as many small moves, and as one, four arrows at most.
        let down = 2 * Metrics.rowTravel
        let across = 5.2 * Metrics.columnTravel
        var finely = Trackpad(at: hold)
        XCTAssertEqual(finely.move(to: point(down: down + 0.01)).arrows, 1)
        var sideways = 0
        for x in stride(from: 4, through: across, by: 4) {
            sideways += finely.move(to: CGPoint(x: hold.x + x, y: hold.y + down)).arrows
        }
        var coarsely = Trackpad(at: hold)
        _ = coarsely.move(to: point(down: down + 0.01))
        let atOnce = coarsely.move(to: CGPoint(x: hold.x + across, y: hold.y + down)).arrows

        XCTAssertEqual(finely.direction, .right)
        XCTAssertEqual(sideways, Metrics.arrowsPerRun)
        XCTAssertEqual(atOnce, sideways)
    }

    func testATurnBackOntoTheVerticalAxisCountsTheTravelThatShowedIt() {
        // Right three steps, then four steps down: as many small moves, and as one.
        let across = 3 * Metrics.columnTravel
        let fall = 4 * Metrics.rowTravel
        var finely = Trackpad(at: hold)
        _ = finely.move(to: point(right: across))
        var down = 0
        for y in stride(from: 4, through: fall, by: 4) {
            down += finely.move(to: CGPoint(x: hold.x + across, y: hold.y + y)).arrows
        }
        var coarsely = Trackpad(at: hold)
        _ = coarsely.move(to: point(right: across))
        let atOnce = coarsely.move(to: CGPoint(x: hold.x + across, y: hold.y + fall)).arrows

        XCTAssertEqual(finely.direction, .down)
        XCTAssertEqual(down, 4)
        XCTAssertEqual(atOnce, down)
    }

    // MARK: One step at a time

    /// A step is 32 points of travel every way, and the hold's first arrow takes a step and a half, so a hold that
    /// only shifts a little sends nothing: 1.4 steps send nothing, a step and a half one, and the next comes a step
    /// later (each a hair over, as the thumb's point less the hold's isn't exact).
    func testTheHoldsFirstArrowTakesAStepAndAHalfAndTheNextOneMore() {
        for (axis, step) in [(point(down:), Metrics.rowTravel), (point(right:), Metrics.columnTravel)] {
            var trackpad = Trackpad(at: hold)
            XCTAssertEqual(trackpad.move(to: axis(step + 0.01)).arrows, 0, "step \(step)")
            XCTAssertEqual(trackpad.move(to: axis(1.4 * step)).arrows, 0, "step \(step)")
            XCTAssertEqual(trackpad.move(to: axis(1.5 * step + 0.01)).arrows, 1, "step \(step)")
            XCTAssertEqual(trackpad.move(to: axis(2.5 * step - 0.5)).arrows, 0, "step \(step)")
            XCTAssertEqual(trackpad.move(to: axis(2.5 * step + 0.01)).arrows, 1, "step \(step)")
        }
        XCTAssertEqual(Metrics.rowTravel, 32)
        XCTAssertEqual(Metrics.columnTravel, 32)
        XCTAssertEqual(CGFloat(Metrics.firstArrowSteps), 1.5)
    }

    /// Only the hold's first arrow takes a step and a half: after a turn, the first arrow back takes one.
    func testAnArrowAfterATurnTakesOneStep() {
        var trackpad = Trackpad(at: hold)
        XCTAssertEqual(trackpad.move(to: point(right: 2 * Metrics.columnTravel + 0.01)).arrows, 1)
        let peak = 2 * Metrics.columnTravel + 0.01
        XCTAssertEqual(trackpad.move(to: point(right: peak - Metrics.columnTravel + 0.5)).arrows, 0)
        XCTAssertEqual(trackpad.move(to: point(right: peak - Metrics.columnTravel - 0.01)), .init(direction: .left, arrows: 1))
    }

    /// A turn before any arrow has gone still waits for the hold's step and a half.
    func testATurnBeforeTheFirstArrowStillTakesAStepAndAHalf() {
        var trackpad = Trackpad(at: hold)
        XCTAssertEqual(trackpad.move(to: point(down: Metrics.rowTravel + 1)).arrows, 0)
        let peak = Metrics.rowTravel + 1
        XCTAssertEqual(trackpad.move(to: point(down: peak - Metrics.rowTravel - 1)).arrows, 0)
        XCTAssertEqual(trackpad.direction, .up)
        XCTAssertEqual(trackpad.move(to: point(down: peak - 1.4 * Metrics.rowTravel)).arrows, 0)
        XCTAssertEqual(
            trackpad.move(to: point(down: peak - 1.5 * Metrics.rowTravel - 0.01)), .init(direction: .up, arrows: 1)
        )
    }

    /// A re-grip carries on a drag whose first arrow has gone: a step sends one.
    func testARegripsFirstArrowTakesOneStep() {
        var trackpad = Trackpad(at: hold, afterHold: false)
        XCTAssertEqual(trackpad.move(to: point(down: Metrics.rowTravel - 0.5)).arrows, 0)
        XCTAssertEqual(trackpad.move(to: point(down: Metrics.rowTravel + 0.01)).arrows, 1)
    }

    /// A held thumb's wobble, a few points either way and past the turn-back distance, sends nothing.
    func testTheHoldsWobbleSendsNothing() {
        for axis in [point(down:), point(right:)] {
            var trackpad = Trackpad(at: hold)
            var arrows = 0
            for _ in 0..<5 {
                arrows += trackpad.move(to: axis(7)).arrows
                arrows += trackpad.move(to: axis(-7)).arrows
            }
            XCTAssertEqual(arrows, 0)
        }
    }

    /// A thumb resting just past a step's edge, wobbling back and forth across it and past the turn-back distance,
    /// sends that step's arrow and no more, either way.
    func testWobblingAcrossAStepsEdgeSendsNoMore() {
        for (axis, step) in [(point(down:), Metrics.rowTravel), (point(right:), Metrics.columnTravel)] {
            var trackpad = Trackpad(at: hold)
            var arrows = trackpad.move(to: axis(1.5 * step + 1)).arrows
            XCTAssertEqual(arrows, 1, "step \(step)")
            for _ in 0..<5 {
                arrows += trackpad.move(to: axis(1.5 * step + 1 - Metrics.turnBack - 2)).arrows
                arrows += trackpad.move(to: axis(1.5 * step + 1)).arrows
            }
            XCTAssertEqual(arrows, 1, "step \(step)")
        }
    }

    // MARK: Four at most, never repeating

    /// However far the thumb goes, or however long it's held there, a run sends four arrows: one per row or column
    /// of travel after the first, and nothing timed.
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
        XCTAssertEqual(trackpad.move(to: point(down: 5 * Metrics.rowTravel)).arrows, 4)
        XCTAssertEqual(trackpad.move(to: point(down: 200)).arrows, 0)

        // Back from the furthest point, 200: one step up is one arrow up.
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
        _ = trackpad.move(to: point(down: 2 * Metrics.rowTravel))
        XCTAssertEqual(trackpad.progress, 0.25)
        _ = trackpad.move(to: point(down: 3 * Metrics.rowTravel))
        XCTAssertEqual(trackpad.progress, 0.5)
    }

    // MARK: Driver

    @MainActor
    func testTheDriverSendsByTravelAndShowsTheRun() {
        let recorder = Recorder()
        let driver = recorder.driver()
        let owner = NSObject()
        driver.begin(owner: owner, at: hold, source: .terminal, sendKeyEvent: recorder.send)

        driver.update(owner: owner, at: point(down: 3 * Metrics.rowTravel), now: 1)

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
        driver.update(owner: owner, at: point(down: 5.5 * Metrics.rowTravel), now: 1)

        XCTAssertEqual(driver.end(owner: owner, now: 2), .steered)
        // Half a second: quick swipes carry on, and one after a pause starts afresh. The stick fades over it.
        XCTAssertEqual(GhosttyKeyboardCursorTrackpadDriver.regripWindow, 0.5)
        XCTAssertEqual(driver.feedback.state.fadeOut, 0.5)
        XCTAssertTrue(driver.canRegrip(owner: owner, at: 2.4))
        XCTAssertFalse(driver.canRegrip(owner: owner, at: 2.6))
        XCTAssertFalse(driver.canRegrip(owner: NSObject(), at: 2.3))

        let regrip = CGPoint(x: 120, y: 200)
        driver.regrip(owner: owner, at: regrip, now: 2.4)
        // A re-grip's first arrow takes a step, not the hold's step and a half.
        driver.update(owner: owner, at: CGPoint(x: 120, y: 200 + Metrics.rowTravel + 0.01), now: 2.45)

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
        driver.update(owner: owner, at: point(down: 2 * Metrics.rowTravel), now: 1)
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
        // A space-bar hold's first arrow takes a step and a half too.
        driver.update(owner: owner, at: point(right: 1.4 * Metrics.columnTravel), now: 1)
        XCTAssertEqual(driver.feedback.state.arrowsSent, 0)
        driver.update(owner: owner, at: point(right: 1.6 * Metrics.columnTravel), now: 1.1)
        XCTAssertEqual(driver.feedback.state.arrowsSent, 1)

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

        driver.update(owner: owner, at: point(down: 2 * Metrics.rowTravel), now: 1)
        driver.update(owner: owner, at: point(down: 3 * Metrics.rowTravel), now: 1.1)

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

        driver.update(owner: owner, at: point(down: 5.5 * Metrics.rowTravel), now: 1)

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
