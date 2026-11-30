import XCTest
@testable import VoiceMux

/// The keepalive's close is told apart all the way to the reconnect it starts.
final class VoiceMuxKeepaliveReasonTests: XCTestCase {
    func testKeepaliveDetachIsMarkedClosedByKeepalive() {
        let reason = TmuxSessionController.DetachReason.keepaliveTimeout.terminalDisconnectReason
        XCTAssertEqual(reason.kind, .transportIO)
        XCTAssertTrue(reason.closedByKeepalive)
        XCTAssertTrue(reason.allowsAutomaticReconnect)
        XCTAssertFalse(TmuxSessionController.DetachReason.transportClosed.terminalDisconnectReason.closedByKeepalive)
    }

    func testClassifierMarksKeepaliveTimeout() {
        let reason = GhosttyTerminalDisconnectReasonClassifier.transportStartFailure(
            SSHTmuxControlTransportError.keepaliveTimeout
        )
        XCTAssertEqual(reason.kind, .transportIO)
        XCTAssertTrue(reason.closedByKeepalive)
        let unresponsive = GhosttyTerminalDisconnectReasonClassifier.transportStartFailure(
            SSHTmuxControlTransportError.connectionUnresponsive
        )
        XCTAssertFalse(unresponsive.closedByKeepalive)
    }

    func testRuntimeDisconnectSourceFollowsKeepalive() {
        let keepalive = TerminalDisconnectReason(kind: .transportIO, message: "x", closedByKeepalive: true)
        let lost = TerminalDisconnectReason(kind: .transportIO, message: "x")
        XCTAssertEqual(TerminalReconnectSource.afterRuntimeDisconnect(keepalive), .keepaliveTimeout)
        XCTAssertEqual(TerminalReconnectSource.afterRuntimeDisconnect(lost), .transportLoss)
    }

    func testKeepaliveTimeoutSource() {
        XCTAssertTrue(TerminalReconnectSource.keepaliveTimeout.isAutomatic)
        XCTAssertEqual(TerminalReconnectSource.keepaliveTimeout.traceLabel, "keepalive_timeout")
        let presentation = TerminalRuntimeStatusPresentation.projection(for: .reconnecting(.keepaliveTimeout))
        XCTAssertEqual(presentation.label, "Reconnecting")
    }
}
