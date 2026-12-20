import UIKit
import XCTest
@testable import VoiceMux

/// Something that just failed and may work on another try shows as one toast at the top, and goes by itself (was
/// ToastUITests' split test). The Settings save's stays in ToastUITests: Settings opens from a toolbar button,
/// which accessibility can't activate in process.
@MainActor
final class ToastAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testAFailedSplitShowsAToastAtTheTop() {
        for theme in ["dracula", "voicemuxLight"] {
            AppHarness.launchSeededSimulatorTerminal([
                "VOICEMUX_UI_TEST_THEME": theme,
                "VOICEMUX_UI_TEST_TMUX_WINDOWS": #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#,
                "VOICEMUX_UI_TEST_TMUX_FAIL": "split-window"
            ])
            XCTAssertTrue(AXDriver.tap("terminal.navigation.title"), "no window part in the title")
            XCTAssertTrue(AXDriver.tap("terminal.navigation.window.window-0", timeout: 3), "no window in the menu")
            XCTAssertTrue(AXDriver.tap("terminal.navigation.split-right", timeout: 2), "no Split Right")

            guard let toast = AXDriver.waitForSettled("toast", timeout: 5) else {
                XCTFail("no toast")
                continue
            }
            XCTAssertEqual(AXDriver.find("toast.text")?.accessibilityLabel, "Couldn’t split the pane")
            let screen = AppHarness.root?.bounds ?? .zero
            XCTAssertLessThan(toast.accessibilityFrame.minY, screen.midY, "the toast isn't at the top")
            let title = AXDriver.find("terminal.navigation.title")?.accessibilityFrame ?? .zero
            XCTAssertGreaterThanOrEqual(toast.accessibilityFrame.minY, title.maxY, "the toast covers the top bar")
            AppHarness.attachScreenshot("split-failed-\(theme)", to: self)
            XCTAssertTrue(AXDriver.waitForAbsence("toast", timeout: 6), "the toast didn't go by itself")
        }
    }
}
