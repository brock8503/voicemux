import XCTest
@testable import VoiceMux

/// The screen keeps the keyboard's transition coordinator in its state, where any change to its value runs the
/// screen's whole body again. A fallback token, which nothing on screen shows, isn't such a change.
final class KeyboardTransitionValueTests: XCTestCase {
    func testIssuingAFallbackTokenLeavesTheCoordinatorsValueAlone() {
        var coordinator = GhosttyKeyboardViewportTransitionCoordinator()
        var viewport = GhosttyTerminalViewportCoordinator()
        let keyboardSize = CGSize(width: 402, height: 452)
        XCTAssertEqual(viewport.observeLiveSize(keyboardSize).outcome, .appliedStableSize)
        let request = GhosttyKeyboardViewportTransitionRequest(target: .hidden)
        let first = coordinator.beginTransition(request, viewportCoordinator: &viewport, liveSize: keyboardSize)
        XCTAssertTrue(first.didStart)
        let stored = coordinator

        // The keyboard's second notification for the same hide finds the transition under way and issues a token.
        let again = coordinator.beginTransition(request, viewportCoordinator: &viewport, liveSize: keyboardSize)

        XCTAssertFalse(again.didStart)
        XCTAssertEqual(coordinator, stored)
        XCTAssertNotNil(
            coordinator.completeTransitionFromFallback(
                token: again.fallbackToken,
                viewportCoordinator: &viewport,
                liveSize: CGSize(width: 402, height: 726)
            ),
            "the latest token no longer completes the transition"
        )
    }

    func testAwaitingTheSystemKeyboardStillChangesTheCoordinatorsValue() {
        var coordinator = GhosttyKeyboardViewportTransitionCoordinator()
        let stored = coordinator

        _ = coordinator.prepareUnexpectedHideRecovery()

        XCTAssertNotEqual(coordinator, stored)
    }
}
