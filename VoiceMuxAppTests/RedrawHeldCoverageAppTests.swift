import UIKit
import XCTest
@testable import VoiceMux

/// The held-frame coverage check over a reconnect and a full-screen program's entry (was
/// RedrawSmoothnessHeldCoverageUITests'): a frame held over either shows the rows the pane showed and covers its
/// window. A transition that holds no frame passes; its report says so. Read in process, on every turn of the run
/// loop, so a short hold the UI test's slower reads miss is sampled here.
@MainActor
final class RedrawHeldCoverageAppTests: XCTestCase {
    private typealias Probe = RedrawAppProbe

    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    /// A reconnect while scrolled up with a spinner: a frame held over the restored place covers the pane.
    func testAReconnectsHeldFrameCoversThePane() {
        Probe.launch(redraw: "spinner_fps=12", panes: [0], environment: [
            "VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES": "600",
            "VOICEMUX_UI_TEST_TMUX_DROP_AFTER": "24",
            "VOICEMUX_UI_TEST_TMUX_PRINT_DURING_DROP": "25",
            "VOICEMUX_UI_TEST_TMUX_DISTURB_AFTER_RECONNECT": "1"
        ])
        scrollUpIntoHistory(atLeast: 1, maxSwipes: 4)
        // The pane's probes are gone while the connection is down, so sampling starts once it is back.
        let reconnect = HeldCoverageAppProbe.sample(for: 8, untilHoldEnds: true) {
            XCTAssertNotNil(
                AXDriver.waitFor("terminal.status.reconnecting", timeout: 30), "the connection never dropped"
            )
            XCTAssertTrue(
                AXDriver.waitForAbsence("terminal.status.reconnecting", timeout: 30), "the session never reconnected"
            )
        }
        HeldCoverageAppProbe.assertCover([("reconnect", reconnect)], mustHold: false, in: self)
    }

    /// A full-screen program's entry: a frame held over its first repaint covers the pane. It is measured from the
    /// held view's own placement (the probe's heldShown and heldCover), and a held picture of the program's screen
    /// from its top (heldAlternate).
    func testAFullScreenProgramsEntryHeldFrameCoversThePane() {
        Probe.launch(
            redraw: "alternate_after=12", panes: [0], environment: ["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES": "100"]
        )
        let entry = HeldCoverageAppProbe.sample(for: 20, untilHoldEnds: true) {}
        HeldCoverageAppProbe.assertCover([("alternate_entry", entry)], mustHold: false, in: self)
    }

    /// Slow drags down the terminal, a second apart, until the pane's history is scrolled at least `rows` rows up or
    /// `maxSwipes` are spent, as the UI test's `scrollUpIntoHistory(atLeast:maxSwipes:)` swipes.
    private func scrollUpIntoHistory(atLeast rows: Int, maxSwipes: Int) {
        guard let screen = AXDriver.waitForSettled("terminal.screen", timeout: 5) else {
            return XCTFail("no terminal screen to drag")
        }
        let frame = screen.accessibilityFrame
        for swipe in 1...maxSwipes {
            TouchDriver.drag(
                from: CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.3),
                to: CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.7), steps: 30, stepDelay: 0.02
            )
            AppHarness.spin(timeout: 1)
            let now = Probe.rows()
            print("scrollUpIntoHistory: swipe \(swipe): \(now.map(\.description) ?? "no rows")")
            if let now, now.rowsAboveBottom >= rows { return }
        }
    }
}
