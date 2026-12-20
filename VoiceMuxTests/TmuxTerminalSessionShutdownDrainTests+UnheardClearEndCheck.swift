import UIKit
import XCTest

@testable import VoiceMux

/// While a pane's clear is unheard (`TmuxSessionController.isClearUnheard`) or its synchronized update is open, the
/// pane's state is half drawn: no hold, place or search ends on it. Nor does its end check go round on every main
/// turn waiting: the clear being heard, or the update's close, checks again at once.
extension TmuxTerminalSessionShutdownDrainTests {
    func testNoHoldEndsWhileThePanesClearIsUnheardAndOneEndsRightAfter() async throws {
        let (fixture, managed) = try await makeGridFixture()
        let unheard = UnheardFlag()
        managed.isClearUnheard = { unheard.value }

        managed.beginRedrawSettle(.paneSwitch) { managed.currentFrame() }
        XCTAssertTrue(managed.isHoldingRedraw)
        let checks = managed.redrawSettle.endChecks
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(managed.isHoldingRedraw, "the hold ended while the pane's clear was unheard")
        XCTAssertLessThanOrEqual(managed.redrawSettle.endChecks - checks, 1, "the end check went round while waiting")

        unheard.value = false
        let heard = ContinuousClock.now
        managed.noteClearCaughtUp()
        for _ in 0..<100 where managed.isHoldingRedraw { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertLessThan(ContinuousClock.now - heard, .milliseconds(150), "the hold outlasted the clear being heard")
        await fixture.session.shutdown()
    }

    func testNoHoldEndsInsideAnOpenUpdateAndOneEndsRightAtItsClose() async throws {
        let (fixture, managed) = try await makeGridFixture()

        managed.beginRedrawSettle(.paneSwitch) { managed.currentFrame() }
        managed.noteSynchronizedUpdate(open: true)
        let checks = managed.redrawSettle.endChecks
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(managed.isHoldingRedraw, "the hold ended inside the open update")
        XCTAssertLessThanOrEqual(managed.redrawSettle.endChecks - checks, 1, "the end check went round while waiting")

        let closed = ContinuousClock.now
        managed.noteSynchronizedUpdate(open: false)
        for _ in 0..<100 where managed.isHoldingRedraw { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertLessThan(ContinuousClock.now - closed, .milliseconds(150), "the hold didn't end at the update's close")
        await fixture.session.shutdown()
    }
}

@MainActor
private final class UnheardFlag {
    var value = true
}
