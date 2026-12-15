@testable import VoiceMux
import XCTest

/// While the timer tries a server that can't be reached, the screen keeps its card up over the new connection's
/// opening states, and shows what that try comes to.
@MainActor
final class GhosttyRetryingCardOverlayTests: XCTestCase {
    private static let card = TerminalDisconnectReason(kind: .serverUnreachable, message: "no route")

    func testTheCardStaysUpWhileTheTryOpens() {
        let waiting = GhosttyTerminalStatusOverlayProjection.waitingForPanes(debugStatus: "", registryDebugSummary: "")
        for overlay: GhosttyTerminalStatusOverlayProjection in [.starting, .reconnecting, waiting] {
            XCTAssertEqual(
                GhosttyTerminalPresentationProjector.retryingCardOverlay(overlay, retryingCard: Self.card),
                .failed(message: "no route", reason: Self.card)
            )
        }
    }

    func testATryThatConnectsShowsTheTerminal() {
        XCTAssertEqual(
            GhosttyTerminalPresentationProjector.retryingCardOverlay(.ready, retryingCard: Self.card),
            .ready
        )
    }

    func testATryThatFailsShowsItsOwnCard() {
        let refused = TerminalDisconnectReason(kind: .authentication, message: "denied")
        let failed = GhosttyTerminalStatusOverlayProjection.failed(message: "denied", reason: refused)

        XCTAssertEqual(
            GhosttyTerminalPresentationProjector.retryingCardOverlay(failed, retryingCard: Self.card),
            failed
        )
    }

    func testWithNoTryTheStatusIsTheScreens() {
        XCTAssertEqual(
            GhosttyTerminalPresentationProjector.retryingCardOverlay(.reconnecting, retryingCard: nil),
            .reconnecting
        )
    }
}
