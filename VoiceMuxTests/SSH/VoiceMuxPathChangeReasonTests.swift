import XCTest
@testable import VoiceMux

/// A connection the network check closed after a path change (Wi-Fi to cellular, the network coming back) is told
/// apart all the way to the reconnect it starts, as the keepalive's close is.
final class VoiceMuxPathChangeReasonTests: XCTestCase {
    func testOnlyTheNetworkCheckClosesForAPathChange() {
        XCTAssertEqual(VoiceMuxSSHRootCloseCause(checkReason: VoiceMuxSSHRootService.networkCheckReason), .pathChange)
        XCTAssertEqual(VoiceMuxSSHRootCloseCause(checkReason: "keepalive"), .keepalive)
        XCTAssertNil(VoiceMuxSSHRootCloseCause(checkReason: "foreground"))
    }

    func testTheTransportEndsWithTheConnectionsCloseCause() {
        let lost = NSError(domain: NSPOSIXErrorDomain, code: 54)
        XCTAssertEqual(
            SSHTmuxControlTransport.finishError(closeCause: .pathChange, error: lost) as? SSHTmuxControlTransportError,
            .pathChanged
        )
        XCTAssertEqual(
            SSHTmuxControlTransport.finishError(closeCause: .keepalive, error: lost) as? SSHTmuxControlTransportError,
            .keepaliveTimeout
        )
        XCTAssertEqual(SSHTmuxControlTransport.finishError(closeCause: nil, error: lost) as NSError?, lost)
        XCTAssertNil(SSHTmuxControlTransport.finishError(closeCause: nil, error: nil))
    }

    func testPathChangeDetachIsMarkedAndReconnects() {
        let reason = TmuxSessionController.DetachReason.pathChanged.terminalDisconnectReason
        XCTAssertEqual(reason.kind, .transportIO)
        XCTAssertTrue(reason.closedForPathChange)
        XCTAssertFalse(reason.closedByKeepalive)
        XCTAssertTrue(reason.allowsAutomaticReconnect)
        XCTAssertFalse(TmuxSessionController.DetachReason.transportClosed.terminalDisconnectReason.closedForPathChange)
    }

    func testClassifierMarksPathChanged() {
        let reason = GhosttyTerminalDisconnectReasonClassifier.transportStartFailure(
            SSHTmuxControlTransportError.pathChanged
        )
        XCTAssertEqual(reason.kind, .transportIO)
        XCTAssertTrue(reason.closedForPathChange)
    }

    func testRuntimeDisconnectSourceFollowsPathChange() {
        let changed = TerminalDisconnectReason(kind: .transportIO, message: "x", closedForPathChange: true)
        XCTAssertEqual(TerminalReconnectSource.afterRuntimeDisconnect(changed), .pathChange)
        XCTAssertTrue(TerminalReconnectSource.pathChange.isAutomatic)
        XCTAssertEqual(TerminalReconnectSource.pathChange.traceLabel, "path_change")
        let presentation = TerminalRuntimeStatusPresentation.projection(for: .reconnecting(.pathChange))
        XCTAssertEqual(presentation.label, "Reconnecting")
    }

    /// The screen that was showing stays up while it reconnects, and its scroll places carry over, as after the
    /// keepalive's close.
    @MainActor func testAPathChangeReconnectKeepsTheLastScreen() {
        let lost = TerminalDisconnectReason(kind: .transportIO, message: "x", closedForPathChange: true)
        XCTAssertEqual(
            VoiceMuxRootModel.lastScreenDecision(runtimeState: .disconnected(lost), source: .pathChange, hasFrozenFrame: false),
            .freeze
        )
    }
}
