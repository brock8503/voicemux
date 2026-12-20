import UIKit
import XCTest
@testable import VoiceMux

/// Rows and titles at the largest text size keep their parts where they can be read (was VoiceMuxAppUITests'
/// AX XXXL layout tests).
@MainActor
final class LargestTextAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testRecentSessionTimeMovesUnderTheNameAtTheLargestTextSize() {
        AppHarness.launch(
            [
                "VOICEMUX_DEBUG_SEED_CONNECTION": "1",
                "VOICEMUX_DEBUG_SERVER_NAME": "devbox",
                "VOICEMUX_DEBUG_SERVER_HOST": "example.com",
                "VOICEMUX_DEBUG_SERVER_USERNAME": "tester",
                "VOICEMUX_DEBUG_SERVER_PASSWORD": "password",
                "VOICEMUX_DEBUG_TMUX_SESSION": "workbench"
            ],
            contentSize: .accessibilityExtraExtraExtraLarge
        )
        guard let row = AXDriver.waitFor("library.session.resume", timeout: 5) else { return XCTFail("no row") }
        let labels = AXDriver.labels(inside: row)
        XCTAssertTrue(labels.contains { $0.hasPrefix("devbox, Opened") }, "the time isn't under the name: \(labels)")
        XCTAssertTrue(labels.contains("workbench"), "no session name: \(labels)")
        XCTAssertFalse(labels.contains("just now"), "the time still trails the row")
    }

    func testTerminalTitleStaysInItsCapsuleAtTheLargestTextSize() {
        AppHarness.launchSeededSimulatorTerminal(contentSize: .accessibilityExtraExtraExtraLarge)
        XCTAssertNotNil(AXDriver.waitFor("terminal.navigation.title.pane", timeout: 10))
        guard let title = AXDriver.find("terminal.navigation.title.session")?.accessibilityFrame,
              let navigation = AXDriver.find("terminal.navigation")?.accessibilityFrame else {
            return XCTFail("no title or capsule")
        }
        XCTAssertGreaterThanOrEqual(title.minY, navigation.minY - 1, "the title rose out of its capsule")
        XCTAssertLessThanOrEqual(title.maxY, navigation.maxY + 1, "the title spilled out of its capsule")
    }
}
