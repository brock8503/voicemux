import UIKit
import XCTest
@testable import VoiceMux

/// The shell history key over a slow server (was ShellHistoryUITests' testTheKeyWaitsForTheFirstReadAndThePalette
/// SaysItsLoading): the key waits for the first read, the keys after it closing up meanwhile, and the palette's
/// History tab says the history is loading.
@MainActor
final class ShellHistoryLoadingAppTests: XCTestCase {
    private static let commands = ["ls -la", "make test", "git status --short"]

    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    /// A slow server, though quicker than the cache's 10 s limit.
    func testTheKeyWaitsForTheFirstReadAndThePaletteSaysItsLoading() {
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_UI_TEST_TOOLBAR_KEYS": "history,escape",
            "VOICEMUX_UI_TEST_SHELL_HISTORY": Self.commands.joined(separator: "\u{1e}"),
            "VOICEMUX_UI_TEST_SHELL_HISTORY_DELAY_MS": "9000",
            "VOICEMUX_UI_TEST_TMUX_INPUT_PROBE": "1",
            "VOICEMUX_UI_TEST_TMUX_OPTIONS": "{}"
        ])
        guard let first = AXDriver.waitForSettled("terminal.toolbar-key.0", timeout: 10) else {
            return XCTFail("no key 0")
        }
        XCTAssertTrue(Sched2.isButton(first), "key 0 isn't a button: \(type(of: first))")
        XCTAssertEqual(first.accessibilityLabel, "Escape", "the keys didn't close up while the history key waits")
        XCTAssertNil(historyKey(timeout: 0), "the key showed before there was anything to list")
        AppHarness.attachScreenshot("shell-history-key-waiting", to: self)

        XCTAssertTrue(TouchDriver.longPress("terminal.toolbar-key.0", duration: 1.2))
        Sched2.button("terminal.shortcuts.tab.history", timeout: 5)
        XCTAssertTrue(TouchDriver.tap("terminal.shortcuts.tab.history", timeout: 5), "the palette has no History tab")
        guard let note = AXDriver.waitFor("terminal.shortcuts.history.note", timeout: 3) else {
            return XCTFail("the tab didn't say it's loading")
        }
        XCTAssertTrue(
            note is UILabel || note.accessibilityTraits.contains(.staticText),
            "the loading note isn't a static text: \(type(of: note))"
        )
        XCTAssertEqual(note.accessibilityLabel, "Loading history…")
        AppHarness.attachScreenshot("shell-history-palette-loading", to: self)
        XCTAssertNotNil(
            Sched2.button("terminal.shortcuts.history.entry.0", timeout: 15), "the history never came"
        )
        guard let screen = AXDriver.find("terminal.screen")?.accessibilityFrame else { return XCTFail("no terminal") }
        TouchDriver.tap(at: CGPoint(x: screen.midX, y: screen.minY + screen.height * 0.1))

        guard let key = historyKey(timeout: 10) else { return XCTFail("the key never showed once the history came") }
        let id = (key.value(forKey: "accessibilityIdentifier") as? String) ?? ""
        XCTAssertEqual(id, "terminal.toolbar-key.0")
        XCTAssertTrue(openMenu(id, until: "git status --short"), "the menu never listed the newest command")
        let entry = AXDriver.find("terminal.shell-history.entry.0")
        XCTAssertEqual(entry?.accessibilityLabel, "git status --short")
        XCTAssertTrue(entry.map(Sched2.isButton) ?? false, "the menu's newest command isn't a button")
    }

    /// The hist key, wherever it sits: a toolbar key labelled Shell History, a button as the UI test's query had it.
    private func historyKey(timeout: TimeInterval) -> NSObject? {
        var key: NSObject?
        AppHarness.spin(timeout: timeout) {
            key = AXDriver.findAll { $0.hasPrefix("terminal.toolbar-key.") }
                .first { $0.accessibilityLabel == "Shell History" && Sched2.isButton($0) }
            return key != nil
        }
        return key
    }

    /// Opens the key's menu, with a touch, until `command` is in it: a first open may beat the read.
    private func openMenu(_ id: String, until command: String) -> Bool {
        let listed = {
            AXDriver.findAll { $0.hasPrefix("terminal.shell-history.entry.") }
                .contains { $0.accessibilityLabel == command }
        }
        guard let screen = AppHarness.root?.bounds else { return false }
        for _ in 0..<5 {
            XCTAssertNotNil(AXDriver.waitForSettled(id, timeout: 3), "no \(id)")
            TouchDriver.tap(id)
            if AppHarness.spin(timeout: 3, until: listed) { return true }
            TouchDriver.tap(at: CGPoint(x: screen.midX, y: screen.height * 0.15))
            AppHarness.spin(timeout: 1)
        }
        return false
    }
}
