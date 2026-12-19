import XCTest
@testable import VoiceMux

/// The harness's own check, after ComposerEmptyEnterUITests: the composer's Send, with nothing written, sends the
/// pane exactly one Enter. Read from the simulated server's input probe itself, not its accessibility value.
@MainActor
final class ComposerEmptyEnterAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testAnEmptySendIsExactlyOneEnter() {
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_UI_TEST_TMUX_INPUT_PROBE": "1",
            "VOICEMUX_UI_TEST_TMUX_OPTIONS": "{}"
        ])
        XCTAssertTrue(AXDriver.tap("terminal.composer.toggle", timeout: 10))
        XCTAssertNotNil(AXDriver.waitFor("terminal.composer.field", timeout: 5), "the composer didn't open")
        guard let send = AXDriver.waitFor("terminal.composer.send", timeout: 5) else {
            return XCTFail("no Send")
        }
        XCTAssertTrue(AXDriver.isEnabled(send), "Send is off with nothing written")
        let probe = SimulatedTmuxInputProbe.shared
        XCTAssertEqual(probe.received, Data(), "the pane had input before Send")

        XCTAssertTrue(AXDriver.tap("terminal.composer.send"))

        XCTAssertTrue(AppHarness.spin(timeout: 5) { !probe.received.isEmpty }, "tmux received nothing")
        // Nothing more follows it.
        AppHarness.spin(timeout: 1.5)
        XCTAssertEqual(probe.received, Data("\r".utf8), "tmux received \(Array(probe.received)), not one Enter")
        // Found again: SwiftUI makes a new element for the button once it sends.
        let sendAfter = AXDriver.waitFor("terminal.composer.send", timeout: 5)
        XCTAssertTrue(sendAfter.map(AXDriver.isEnabled) ?? false, "Send didn't come back")
    }
}
