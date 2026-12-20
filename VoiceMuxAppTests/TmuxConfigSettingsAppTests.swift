import UIKit
import XCTest
@testable import VoiceMux

/// Settings over a session say where each setting comes from, over the simulated tmux server through the real
/// controller and transport (replaces TmuxConfigSettingsUITests' two rows, each proven by mutation).
@MainActor
final class TmuxConfigSettingsAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    private func launch(_ options: [String: String]) {
        let data = try? JSONSerialization.data(withJSONObject: options, options: [.sortedKeys])
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_UI_TEST_TMUX_OPTIONS": data.flatMap { String(bytes: $0, encoding: .utf8) } ?? "{}"
        ])
    }

    /// The Settings row (a list cell) that holds `key`'s element, as `app.cells.containing(identifier:)`.
    private func cell(holding key: String) -> UIView? {
        guard let frame = AXDriver.find(key)?.accessibilityFrame, let window = AppHarness.root else { return nil }
        let middle = CGPoint(x: frame.midX, y: frame.midY)
        var hit: UIView?
        func walk(_ view: UIView) {
            if view is UICollectionViewCell, view.convert(view.bounds, to: nil).contains(middle) { hit = view }
            view.subviews.forEach(walk)
        }
        walk(window)
        return hit
    }

    private func waitForSource(_ key: String, _ value: String, line: UInt = #line) {
        let id = "settings.source.\(key)"
        XCTAssertTrue(AXDriver.scroll("settings.form") { AXDriver.find(id) != nil }, "no source for \(key)", line: line)
        let read = AppHarness.spin(timeout: 5) { AXDriver.find(id)?.accessibilityValue == value }
        XCTAssertTrue(read, "\(key) source is \(String(describing: AXDriver.find(id)?.accessibilityValue))", line: line)
    }

    func testTmuxThemeShowsSourceAndCanBeOverridden() {
        launch(["@voicemux-theme": "latte"])
        AppHarness.openSettingsFromTerminal()
        XCTAssertNotNil(AXDriver.waitFor("settings.tmux.header", timeout: 5), "no tmux config header")
        XCTAssertEqual(AXDriver.find("settings.tmux.header")?.accessibilityLabel, "Config from: UI Test Server (tmux)")
        waitForSource("theme", "tmux")
        for (key, control) in [("theme", "settings.theme"), ("font", "settings.typeface")] {
            XCTAssertTrue(AXDriver.scroll("settings.form") { AXDriver.find("settings.source.\(key)") != nil })
            let row = cell(holding: "settings.source.\(key)")
            XCTAssertNotNil(row, "no row holds the \(key) source")
            XCTAssertTrue(
                row != nil && row === cell(holding: control), "the \(key) source isn't in the row of \(control)"
            )
        }
        XCTAssertTrue(AXDriver.scroll("settings.form") { AXDriver.find("Latte") != nil }, "no theme row")
        let latteSelected = { AXDriver.find("Latte")?.accessibilityTraits.contains(.selected) == true }
        XCTAssertTrue(latteSelected(), "the theme shown is the one tmux sets")
        XCTAssertNil(AXDriver.find("settings.useTmux.theme"), "nothing to go back to")

        XCTAssertTrue(AXDriver.tap("Dracula"))
        waitForSource("theme", "This iPhone, tmux: Catppuccin Latte")
        guard let useTmux = AXDriver.waitFor("settings.useTmux.theme", timeout: 3) else {
            return XCTFail("no Use tmux value")
        }
        XCTAssertEqual(useTmux.accessibilityLabel, "Use tmux value")

        XCTAssertTrue(AXDriver.tap("settings.useTmux.theme"))
        waitForSource("theme", "tmux")
        XCTAssertTrue(AppHarness.spin(timeout: 3, until: latteSelected), "the tmux theme is back on screen")
        XCTAssertTrue(AXDriver.waitForAbsence("settings.useTmux.theme", timeout: 3))

        waitForSource("predictsTyping", "Default")
    }

    func testNewerSchemaAsksForAnUpdate() {
        launch(["@voicemux-schema": "99"])
        AppHarness.openSettingsFromTerminal()
        // The words the user sees, as the UI test pinned them: not the app's constant, which a wording break
        // would change too.
        let message = "Your tmux config uses a newer VoiceMux config format. Update the app."
        let shown = AXDriver.scroll("settings.form") { AXDriver.find(message) != nil }
        XCTAssertTrue(shown, "no update message in Settings")
        XCTAssertTrue(AXDriver.tap("settings.tmuxProblems"))
        XCTAssertNotNil(AXDriver.waitFor("tmuxProblems.list", timeout: 3))
        XCTAssertNotNil(AXDriver.waitFor(message, timeout: 3), "no update message with the problems")
    }
}
