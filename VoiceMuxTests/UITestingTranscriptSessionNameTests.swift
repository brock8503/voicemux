import Foundation
import XCTest

@testable import VoiceMux

/// The canned attach a UI test gets without a simulated server attaches under the session the workspace names:
/// the app adopts the name tmux attaches under, so any other name would rename the test's workspace.
final class UITestingTranscriptSessionNameTests: XCTestCase {
    private static let ready = ["VOICEMUX_UI_TEST_INPUT_READY": "1"]

    func testTheCannedAttachNamesTheWorkspacesSession() {
        let chunks = VoiceMuxAppDependencies.uiTestingTransportChunks(
            viewport: nil, sessionName: "ui-test", environment: Self.ready
        )
        let text = chunks.compactMap { String(bytes: $0, encoding: .utf8) }.joined()
        XCTAssertTrue(text.contains("%session-changed $42 ui-test\n"), text)
        XCTAssertFalse(text.contains("$42 main"), text)
    }

    func testTheCannedAttachAtTheClientsSizeNamesTheWorkspacesSessionToo() {
        let chunks = VoiceMuxAppDependencies.uiTestingTransportChunks(
            viewport: TmuxControlViewport(columns: 50, rows: 30, pixelWidth: 0, pixelHeight: 0),
            sessionName: "ui-test",
            environment: Self.ready
        )
        let text = chunks.compactMap { String(bytes: $0, encoding: .utf8) }.joined()
        XCTAssertTrue(text.contains("%session-changed $42 ui-test\n"), text)
        XCTAssertTrue(text.contains(" 50 30 "), "not at the client's size: \(text)")
    }
}
