import XCTest

@testable import VoiceMux

/// A cleared pane's renderer wake waits for main to hear of the clear, per pane, and the cap or the pane's end lets it
/// go (`TmuxClearWakeHolds`).
final class TmuxClearWakeHoldsTests: XCTestCase {
    private let start = ContinuousClock.now

    func testOnlyTheClearedPanesWakeWaitsAndRunsWhenMainHearsOfTheClear() throws {
        var holds = TmuxClearWakeHolds()
        _ = holds.begin(1, at: start)
        XCTAssertTrue(holds.withholds(1))
        XCTAssertFalse(holds.withholds(2), "another pane's wake never waits on this clear")
        let released = try XCTUnwrap(holds.heard(1, at: start + .milliseconds(30)))
        XCTAssertTrue(released.wake, "the wake withheld runs at the release")
        XCTAssertEqual(released.heldFor, .milliseconds(30))
        XCTAssertFalse(holds.withholds(1), "once released, the pane's wakes run at once")
        XCTAssertNil(holds.heard(1, at: start + .milliseconds(40)), "a second word finds nothing")
    }

    func testMainHearingOfTheFirstOfTwoClearsKeepsTheSecondsHold() throws {
        var holds = TmuxClearWakeHolds()
        _ = holds.begin(1, at: start)
        XCTAssertTrue(holds.withholds(1))
        _ = holds.begin(1, at: start + .milliseconds(20))
        XCTAssertNil(holds.heard(1, at: start + .milliseconds(40)), "the second clear is still unheard")
        XCTAssertTrue(holds.withholds(1))
        let released = try XCTUnwrap(holds.heard(1, at: start + .milliseconds(60)))
        XCTAssertTrue(released.wake)
        XCTAssertEqual(released.heldFor, .milliseconds(60), "the hold counts from its first clear")
    }

    func testAReleaseWithNoWakeWithheldHasNothingToRun() throws {
        var holds = TmuxClearWakeHolds()
        _ = holds.begin(1, at: start)
        XCTAssertEqual(try XCTUnwrap(holds.heard(1, at: start)).wake, false)
    }

    func testTheCapCountsFromTheHoldsFirstClear() throws {
        var holds = TmuxClearWakeHolds()
        let first = try XCTUnwrap(holds.begin(1, at: start))
        XCTAssertTrue(holds.withholds(1))
        XCTAssertNil(holds.begin(1, at: start + .milliseconds(100)), "a second clear joins the hold, with no cap")
        let released = try XCTUnwrap(holds.release(1, generation: first, at: start + TmuxClearWakeHolds.cap))
        XCTAssertTrue(released.wake, "the first clear's cap ends the hold, the second clear's included")
        XCTAssertEqual(released.heldFor, TmuxClearWakeHolds.cap)
        XCTAssertFalse(holds.withholds(1))
    }

    func testAnOldCapDoesNotEndANewerHold() throws {
        var holds = TmuxClearWakeHolds()
        let first = try XCTUnwrap(holds.begin(1, at: start))
        XCTAssertNotNil(holds.heard(1, at: start + .milliseconds(10)))
        _ = holds.begin(1, at: start + .milliseconds(100))
        XCTAssertNil(holds.release(1, generation: first, at: start + TmuxClearWakeHolds.cap), "the ended hold's cap")
        XCTAssertTrue(holds.withholds(1), "the newer hold stands")
    }

    func testAPaneGoneOrTheSessionEndedLeavesNothingToRelease() throws {
        var holds = TmuxClearWakeHolds()
        let one = try XCTUnwrap(holds.begin(1, at: start))
        let two = try XCTUnwrap(holds.begin(2, at: start))
        holds.forget(1)
        XCTAssertFalse(holds.withholds(1))
        XCTAssertNil(holds.release(1, generation: one, at: start + TmuxClearWakeHolds.cap))
        holds.removeAll()
        XCTAssertTrue(holds.isEmpty)
        XCTAssertNil(holds.release(2, generation: two, at: start + TmuxClearWakeHolds.cap))
    }
}

/// The controller's side: the cap's timer and what ends it.
@MainActor
final class TmuxSessionControllerClearWakeTests: TmuxControllerTestCase {
    /// A stand-in surface, never called: only a pane with a surface begins a hold, so each test removes it right after
    /// `holdWakes`. A hold's end ends its synchronized update and redraws the pane, which with it still there would
    /// hand Ghostty this pointer.
    private static let fakeSurface = TmuxSessionController.TerminalSurfaceHandle(
        value: OpaquePointer(bitPattern: 0x10)!
    )

    func testTheCapEndsAHoldMainNeverAnswers() async throws {
        let harness = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        let controller = harness.controller
        let state = controller.queue.sync {
            controller.surfacesByPaneID[1] = Self.fakeSurface
            controller.holdWakes(afterClearing: [1, 2])
            controller.surfacesByPaneID.removeValue(forKey: 1)
            return (controller.clearWakeHolds.isEmpty, controller.clearWakeTimers.keys.sorted())
        }
        XCTAssertFalse(state.0)
        XCTAssertEqual(state.1, [1], "only a pane with a surface waits")
        try await Task.sleep(for: TmuxClearWakeHolds.cap + .milliseconds(150))
        let after = controller.queue.sync {
            (controller.clearWakeHolds.isEmpty, controller.clearWakeTimers.isEmpty)
        }
        XCTAssertTrue(after.0, "the cap released the hold")
        XCTAssertTrue(after.1)
    }

    func testMainHearingOfTheClearEndsItsHoldAndTimer() async throws {
        let harness = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        let controller = harness.controller
        controller.queue.sync {
            controller.surfacesByPaneID[1] = Self.fakeSurface
            controller.holdWakes(afterClearing: [1])
            controller.surfacesByPaneID.removeValue(forKey: 1)
        }
        controller.clearHeard(1)
        let after = controller.queue.sync {
            (controller.clearWakeHolds.isEmpty, controller.clearWakeTimers.isEmpty)
        }
        XCTAssertTrue(after.0)
        XCTAssertTrue(after.1)
    }

    func testAPaneGoneOrTheSessionEndingCancelsItsTimer() async throws {
        let harness = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        let controller = harness.controller
        let afterForget = controller.queue.sync {
            controller.surfacesByPaneID[1] = Self.fakeSurface
            controller.surfacesByPaneID[2] = Self.fakeSurface
            controller.holdWakes(afterClearing: [1, 2])
            controller.forgetClearWake(of: 1)
            return controller.clearWakeTimers.keys.sorted()
        }
        XCTAssertEqual(afterForget, [2])
        let afterEnd = controller.queue.sync {
            controller.endClearWakes()
            controller.surfacesByPaneID.removeValue(forKey: 1)
            controller.surfacesByPaneID.removeValue(forKey: 2)
            return (controller.clearWakeHolds.isEmpty, controller.clearWakeTimers.isEmpty)
        }
        XCTAssertTrue(afterEnd.0)
        XCTAssertTrue(afterEnd.1)
    }
}
