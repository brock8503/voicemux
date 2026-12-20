import UIKit
import XCTest
@testable import VoiceMux

/// Toolbar and composer items set by the tmux config, over the simulated tmux server through the real
/// controller and transport (replaces TmuxConfigComposerUITests and a TmuxConfigToolbarUITests row, each proven
/// by mutation).
@MainActor
final class TmuxConfigAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    private func launch(_ options: [String: String]) {
        let data = try? JSONSerialization.data(withJSONObject: options, options: [.sortedKeys])
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_UI_TEST_TMUX_OPTIONS": data.flatMap { String(bytes: $0, encoding: .utf8) } ?? "{}",
            "VOICEMUX_UI_TEST_TMUX_INPUT_PROBE": "1"
        ])
    }

    private var sent: String { SimulatedTmuxInputProbe.describe(SimulatedTmuxInputProbe.shared.received) }

    private var draft: String? { (AXDriver.textInput("terminal.composer.field") as? UITextView)?.text }

    func testClaudeComposerRowInsertsAndSends() {
        launch([
            "@voicemux-app-format": "#{pane_current_command}",
            "@voicemux-composer-zsh": "@u esc",
            "@voicemux-alias-u": #"label=think insert="ultrathink ""#
        ])
        XCTAssertTrue(AXDriver.tap("terminal.composer.toggle", timeout: 10))
        XCTAssertNotNil(AXDriver.waitFor("terminal.composer.item.0", timeout: 10), "the composer has no row")
        let labelled = AppHarness.spin(timeout: 10) {
            AXDriver.find("terminal.composer.item.0")?.accessibilityLabel == "think"
        }
        XCTAssertTrue(labelled, "the row has no think alias")
        XCTAssertNotNil(AXDriver.find("terminal.composer.item.1"), "the row has no Escape")

        XCTAssertNotNil(AXDriver.waitForSettled("terminal.composer.item.0", timeout: 3))
        // A composer-row item is a tap gesture that accessibility's activation doesn't press: a real touch.
        XCTAssertTrue(TouchDriver.tap("terminal.composer.item.0"))
        let filled = AppHarness.spin(timeout: 5) { self.draft == "ultrathink " }
        XCTAssertTrue(filled, "draft is \(String(describing: draft))")

        XCTAssertTrue(TouchDriver.tap("terminal.composer.item.1"))
        let escaped = AppHarness.spin(timeout: 5) { self.sent == #"\e"# }
        XCTAssertTrue(escaped, "tmux received \(sent)")
        XCTAssertEqual(draft, "ultrathink ", "a key from the row leaves the draft alone")
    }

    func testTmuxInsertAliasOpensComposerWithItsText() {
        launch([
            "@voicemux-toolbar-default": "@note",
            "@voicemux-alias-note": #"label=note insert="git commit -m ""#
        ])
        let labelled = AppHarness.spin(timeout: 10) {
            AXDriver.find("terminal.toolbar-key.0")?.accessibilityLabel == "note"
        }
        XCTAssertTrue(labelled, "the toolbar has no note alias")
        XCTAssertNotNil(AXDriver.waitForSettled("terminal.toolbar-key.0", timeout: 3))
        // A toolbar key is a tap gesture that accessibility's activation doesn't press: a real touch.
        XCTAssertTrue(TouchDriver.tap("terminal.toolbar-key.0"))
        XCTAssertNotNil(AXDriver.waitFor("terminal.composer.field", timeout: 5), "the composer didn't open")
        let filled = AppHarness.spin(timeout: 3) { self.draft == "git commit -m " }
        XCTAssertTrue(filled, "draft is \(String(describing: draft))")
    }
}
