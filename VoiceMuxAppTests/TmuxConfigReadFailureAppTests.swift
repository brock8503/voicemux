import SwiftUI
import UIKit
import XCTest
@testable import VoiceMux

/// When the server's tmux config can't be read, Settings' tmux section says so in a warning line, with Try Again
/// (was TmuxConfigReadFailureUITests). The app's model is told it left the front and came back, as the scene's
/// phase tells it; the read on coming back fails.
@MainActor
final class TmuxConfigReadFailureAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testAnUnreadableTmuxConfigShowsAWarningLineWithTryAgain() {
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_UI_TEST_TMUX_OPTIONS": #"{"@voicemux-theme":"latte"}"#,
            // The first read works, so Settings has a tmux config to show; the read on coming back to the front, and
            // Try Again's, fail.
            "VOICEMUX_UI_TEST_TMUX_CONFIG_READS_THAT_WORK": "1"
        ])
        Sched2.button("terminal.navigation", timeout: 5)
        guard let model = AppHarness.model else { return XCTFail("no root model") }
        for phase: ScenePhase in [.inactive, .background, .inactive, .active] {
            model.handleAppLifecyclePhase(VoiceMuxAppLifecycleProjection(scenePhase: phase).appLifecyclePhase)
            AppHarness.spin(timeout: 0.3)
        }
        XCTAssertNotNil(Sched2.button("terminal.navigation", timeout: 10), "the terminal didn't come back")
        XCTAssertTrue(TouchDriver.tap("terminal.navigation"))
        for _ in 0..<6 where AXDriver.waitFor("terminal.navigation.back", timeout: 1) != nil {
            Sched2.button("terminal.navigation.back")
            XCTAssertTrue(TouchDriver.tap("terminal.navigation.back"))
        }
        Sched2.button("terminal.navigation.settings", timeout: 2)
        XCTAssertTrue(TouchDriver.tap("terminal.navigation.settings"))
        XCTAssertNotNil(AXDriver.navigationBar("Settings", timeout: 5), "Settings didn't open: no Settings bar")

        guard let warning = reveal("settings.tmux.read-failed") else {
            return XCTFail("no warning line in the tmux section")
        }
        let label = warning.accessibilityLabel ?? ""
        XCTAssertTrue(label.contains("Couldn’t read the server’s tmux config."), "the line says: \(label)")
        XCTAssertEqual(
            AXDriver.find("settings.tmuxProblems")?.accessibilityValue, "No problems in the earlier copy"
        )
        XCTAssertNotNil(
            Sched2.button("settings.tmux.read-failed.retry", timeout: 0), "no Try Again with a session open"
        )
        XCTAssertTrue(TouchDriver.tap("settings.tmux.read-failed.retry"))
        AppHarness.spin(timeout: 1)
        XCTAssertNotNil(
            AXDriver.waitFor("settings.tmux.read-failed", timeout: 3), "a read that still fails lost the line"
        )
    }

    /// Scrolls Settings until `key` is on screen, clear of the bars.
    private func reveal(_ key: String) -> NSObject? {
        let window = AppHarness.root?.bounds ?? .zero
        let visible = AXDriver.scroll("settings.form") {
            guard let element = AXDriver.find(key) else { return false }
            return window.insetBy(dx: 0, dy: 60).contains(element.accessibilityFrame)
        }
        return visible ? AXDriver.waitForSettled(key, timeout: 3) : nil
    }
}
