import UIKit
import XCTest
@testable import VoiceMux

/// The toolbar's shell history key and the palette's History tab over the simulated tmux server: the pane's shell
/// is asked of tmux through the real controller, its history file comes from `VOICEMUX_UI_TEST_SHELL_HISTORY` as in
/// the UI tests, and `VOICEMUX_UI_TEST_SHELL_HISTORY_BUMP` has the shell run one more command and bump
/// `@voicemux-hist`. Replaces ShellHistoryUITests' testACommandRunWhileTheMenuIsOpenAppearsInIt,
/// testAFullHistoryOpensOnTheNewestCommandWithItsHeader, testSetUpInstantHistoryIsInSettingsNotTheMenu,
/// testTheMenuListsThePanesCommandsNewestNearestTheKey and testThePalettesHistoryTabPicksACommand, each proven by
/// mutation.
@MainActor
final class ShellHistoryAppTests: XCTestCase {
    private static let commands = ["ls -la", "make test", "git status --short"]

    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testACommandRunWhileTheMenuIsOpenAppearsInIt() {
        launch(environment: ["VOICEMUX_UI_TEST_SHELL_HISTORY_BUMP": "12000:docker compose up"])
        guard let key = openPanel(until: "git status --short") else { return }
        let id = identifier(of: key)
        // The bump comes 12 s after the client follows @voicemux-hist: the shell hasn't run the command yet, so it
        // runs while the menu is open.
        XCTAssertTrue(SimulatedShellHistoryLog.shared.all.isEmpty, "the shell ran the command before the menu opened")
        XCTAssertNil(entry("docker compose up"), "the command was listed before it ran")
        AppHarness.attachScreenshot("shell-history-before-bump", to: self)

        // Looked at every 0.05 s while waiting, with no press of the key: a close, and so any reopen, shows as the
        // key not reading Open or the panel gone, so the row can only come into the menu opened above.
        var closedMeanwhile = false
        let added = AppHarness.spin(timeout: 25) {
            if AXDriver.find(id)?.accessibilityValue != "Open" || AXDriver.find("terminal.shell-history.panel") == nil {
                closedMeanwhile = true
            }
            return self.entry("docker compose up") != nil
        }
        XCTAssertTrue(added, "the open menu never listed the new command")
        XCTAssertFalse(closedMeanwhile, "the menu closed (and was opened again) before the command came")
        XCTAssertEqual(
            SimulatedShellHistoryLog.shared.all, ["docker compose up"], "the shell didn't run the command once"
        )
        XCTAssertEqual(AXDriver.find(id)?.accessibilityValue, "Open", "the menu closed")
        _ = AXDriver.waitForSettled("terminal.shell-history.entry.0", timeout: 2)
        guard let new = entry("docker compose up"), let previous = entry("git status --short") else {
            return XCTFail("rows: \(rowLabels())")
        }
        XCTAssertGreaterThan(
            new.accessibilityFrame.minY, previous.accessibilityFrame.minY, "the new command isn't nearest the key"
        )
        AppHarness.attachScreenshot("shell-history-after-bump", to: self)
    }

    /// With a full history (50 commands, more than the list shows at once) the list opens on the newest, next to
    /// the key, with no scrolling, and its header naming the shell and server is on screen; scrolling up reaches the
    /// oldest. The list is most of the screen wide.
    func testAFullHistoryOpensOnTheNewestCommandWithItsHeader() {
        let fifty = (1...50).map { "command \($0)" }
        launch(history: fifty)
        guard let key = openPanel(until: "command 50") else { return }
        guard let newest = AXDriver.waitForSettled("terminal.shell-history.entry.0", timeout: 3),
              let header = AXDriver.find("terminal.shell-history.header"),
              let panel = AXDriver.find("terminal.shell-history.panel"),
              let screen = AppHarness.root?.bounds else { return XCTFail("no row, header or panel") }
        XCTAssertEqual(newest.accessibilityLabel, "command 50")
        AppHarness.attachScreenshot("shell-history-fifty", to: self)
        let newestFrame = newest.accessibilityFrame, headerFrame = header.accessibilityFrame
        let panelWidth = panel.accessibilityFrame.width
        XCTAssertTrue(AXDriver.isHittable(newest), "the newest command needs a scroll to reach: \(newestFrame)")
        XCTAssertTrue(screen.contains(newestFrame), "the newest command is off screen: \(newestFrame)")
        XCTAssertLessThan(newestFrame.maxY, key.accessibilityFrame.minY, "the newest isn't above the key")
        let headerLabel = header.accessibilityLabel ?? ""
        XCTAssertTrue(headerLabel.hasSuffix(" · last 50"), "no header: \(headerLabel)")
        XCTAssertTrue(
            screen.contains(headerFrame) && AXDriver.isHittable(header), "the header is off screen: \(headerFrame)"
        )
        XCTAssertGreaterThanOrEqual(panelWidth, min(screen.width * 0.85, 340), "the list is \(panelWidth) wide")
        XCTAssertLessThanOrEqual(newestFrame.height, 44, "a one-line row is \(newestFrame.height) tall")
        if let orb = AXDriver.find("agent.dock.voice")?.accessibilityFrame {
            let rows = headerFrame.union(newestFrame)
            XCTAssertFalse(rows.intersects(orb), "the list runs under the voice orb: \(rows), \(orb)")
        }

        // Scrolling up goes back to the oldest: the UI test's drags, from three header heights below the header's
        // top down to the newest.
        let oldest = { AXDriver.find("terminal.shell-history.entry.49") }
        XCTAssertEqual(oldest()?.accessibilityLabel, "command 1")
        for _ in 0..<12 where !(oldest().map(AXDriver.isHittable) ?? false) {
            guard let top = AXDriver.find("terminal.shell-history.header")?.accessibilityFrame,
                  let bottom = AXDriver.find("terminal.shell-history.entry.0")?.accessibilityFrame else { break }
            let end = min(bottom.midY, panel.accessibilityFrame.maxY - 8)
            TouchDriver.drag(from: CGPoint(x: top.midX, y: top.minY + 3 * top.height), to: CGPoint(x: top.midX, y: end))
            AppHarness.spin(timeout: 0.3) { oldest().map(AXDriver.isHittable) ?? false }
        }
        AppHarness.attachScreenshot("shell-history-oldest", to: self)
        XCTAssertTrue(oldest().map(AXDriver.isHittable) ?? false, "scrolling up never reached the oldest command")
    }

    /// The menu lists only commands, even for a pane without the hook; Settings' Set Up Instant History shows each
    /// shell's one line and Copy.
    func testSetUpInstantHistoryIsInSettingsNotTheMenu() {
        launch()
        guard let key = openPanel(until: "git status --short") else { return }
        let id = identifier(of: key)
        XCTAssertFalse(shows("instant history"), "the menu still offers to set up instant history")
        dismissPanel(id)
        XCTAssertNotEqual(AXDriver.find(id)?.accessibilityValue, "Open", "the menu stayed over the terminal")

        AppHarness.openSettingsFromTerminal()
        let shown = AXDriver.scroll("settings.form") {
            guard let setUp = AXDriver.find("settings.shell-history.setup"),
                  let form = AXDriver.find("settings.form") else { return false }
            return form.accessibilityFrame.contains(setUp.accessibilityFrame)
        }
        XCTAssertTrue(shown, "Settings has no Set Up Instant History")
        XCTAssertTrue(AXDriver.tap("settings.shell-history.setup"))
        guard let line = AXDriver.waitFor("settings.shell-history.setup.zsh.line", timeout: 3) else {
            return XCTFail("the zsh line isn't shown")
        }
        XCTAssertTrue(line.accessibilityLabel?.contains("shell-hook zsh") == true, line.accessibilityLabel ?? "")
        XCTAssertTrue(shows("Add to ~/.zshrc"), "the zsh line doesn't say where it goes")
        XCTAssertNotNil(AXDriver.find("settings.shell-history.setup.zsh.copy"), "no Copy")
        AppHarness.attachScreenshot("shell-history-set-up", to: self)
        XCTAssertTrue(AXDriver.tap("settings.shell-history.setup.zsh.copy"))
        XCTAssertTrue(AppHarness.spin(timeout: 2) { self.shows("Copied") }, "Copy didn't say it copied")
    }

    func testTheMenuListsThePanesCommandsNewestNearestTheKey() {
        launch()
        guard let key = historyKey() else { return XCTFail("the history key never showed") }
        XCTAssertEqual(key.accessibilityLabel, "Shell History")
        let id = identifier(of: key)
        guard openPanel(until: "git status --short") != nil else { return }
        _ = AXDriver.waitForSettled("terminal.shell-history.entry.0", timeout: 3)
        guard let newest = entry("git status --short"), let oldest = entry("ls -la") else {
            return XCTFail("the menu has no commands: \(rowLabels())")
        }
        XCTAssertEqual(AXDriver.find("terminal.shell-history.entry.0")?.accessibilityLabel, "git status --short")
        XCTAssertEqual(AXDriver.find("terminal.shell-history.entry.2")?.accessibilityLabel, "ls -la")
        let header = AXDriver.find("terminal.shell-history.header")?.accessibilityLabel ?? ""
        XCTAssertTrue(
            header.hasPrefix("zsh · ") && header.hasSuffix(" · last 50"), "no shell and server header: \(header)"
        )
        XCTAssertGreaterThan(
            newest.accessibilityFrame.minY, oldest.accessibilityFrame.minY, "the newest isn't nearest the key"
        )
        XCTAssertEqual(AXDriver.find(id)?.accessibilityValue, "Open", "the chevron didn't turn while the menu is open")
        AppHarness.attachScreenshot("shell-history-menu", to: self)
        dismissPanel(id)
        let closed = AppHarness.spin(timeout: 3) { AXDriver.find(id)?.accessibilityValue != "Open" }
        XCTAssertTrue(closed, "the chevron didn't turn back when the menu closed")
        AppHarness.attachScreenshot("shell-history-closed", to: self)
    }

    /// The shortcut palette's History tab lists the pane's commands newest first; a tap types one at the prompt.
    func testThePalettesHistoryTabPicksACommand() {
        launch(toolbarKeys: "escape,history")
        guard let escape = AXDriver.waitForSettled("terminal.toolbar-key.0", timeout: 3) else {
            return XCTFail("no key 0")
        }
        // Held near its leading edge: its touch area runs on over the history key's, which a press there would open.
        let frame = escape.accessibilityFrame
        TouchDriver.longPress(at: CGPoint(x: frame.minX + frame.width * 0.15, y: frame.midY), duration: 1.2)
        XCTAssertTrue(AXDriver.tap("terminal.shortcuts.tab.history", timeout: 5), "the palette has no History tab")

        guard let newest = AXDriver.waitFor("terminal.shortcuts.history.entry.0", timeout: 15) else {
            return XCTFail("the History tab lists no commands")
        }
        XCTAssertEqual(newest.accessibilityLabel, "git status --short")
        AppHarness.attachScreenshot("shell-history-palette", to: self)
        let probe = SimulatedTmuxInputProbe.shared
        XCTAssertTrue(AXDriver.tap("terminal.shortcuts.history.entry.2"))

        XCTAssertTrue(AppHarness.spin(timeout: 5) { !probe.received.isEmpty }, "tmux received nothing")
        let typed = AppHarness.spin(timeout: 5) { SimulatedTmuxInputProbe.describe(probe.received) == "ls -la" }
        XCTAssertTrue(typed, "tmux received \(SimulatedTmuxInputProbe.describe(probe.received)), not the command alone")
    }

    /// The simulated shells' log starts empty at each launch, as a new process's does for the UI tests.
    func testTheShellsLogStartsEmptyAtEachLaunch() {
        SimulatedShellHistoryLog.shared.append("left over")
        AppHarness.launch([:])
        XCTAssertTrue(SimulatedShellHistoryLog.shared.all.isEmpty, "the last launch's commands stayed")
    }

    // MARK: Helpers

    /// As ShellHistoryUITests.launch: zsh history from the simulated server, the input probe, `{}` options.
    private func launch(
        history: [String] = ShellHistoryAppTests.commands, toolbarKeys: String = "history,escape",
        environment: [String: String] = [:]
    ) {
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_UI_TEST_TOOLBAR_KEYS": toolbarKeys,
            "VOICEMUX_UI_TEST_SHELL_HISTORY": history.joined(separator: "\u{1e}"),
            "VOICEMUX_UI_TEST_SHELL_HISTORY_DELAY_MS": "0",
            "VOICEMUX_UI_TEST_TMUX_INPUT_PROBE": "1",
            "VOICEMUX_UI_TEST_TMUX_OPTIONS": "{}"
        ].merging(environment) { _, new in new })
        XCTAssertNotNil(AXDriver.waitFor("terminal.toolbar-key.0", timeout: 10))
        XCTAssertNotNil(historyKey(), "the history key never showed")
    }

    /// The hist key, wherever it sits: a toolbar key labelled Shell History.
    private func historyKey(timeout: TimeInterval = 15) -> NSObject? {
        var key: NSObject?
        AppHarness.spin(timeout: timeout) {
            key = AXDriver.findAll { $0.hasPrefix("terminal.toolbar-key.") }
                .first { $0.accessibilityLabel == "Shell History" }
            return key != nil
        }
        return key
    }

    private func identifier(of key: NSObject) -> String {
        (key.value(forKey: "accessibilityIdentifier") as? String) ?? ""
    }

    private func rowLabels() -> [String] {
        AXDriver.findAll { $0.hasPrefix("terminal.shell-history.entry.") }.compactMap(\.accessibilityLabel)
    }

    /// An open menu's row by its command, as the UI test's `app.buttons[command]`.
    private func entry(_ command: String) -> NSObject? {
        AXDriver.findAll { $0.hasPrefix("terminal.shell-history.entry.") }.first { $0.accessibilityLabel == command }
    }

    /// Whether anything on screen has a label holding `text`, as the UI test's `shows`.
    private func shows(_ text: String) -> Bool {
        guard let root = AppHarness.root else { return false }
        return AXDriver.labels(inside: root).contains { $0.contains(text) }
    }

    /// The key is a UIKit button whose touch-up opens and closes its panel: pressed as the UI test does, with a touch.
    private func press(_ id: String) {
        XCTAssertNotNil(AXDriver.waitForSettled(id, timeout: 3), "no \(id)")
        TouchDriver.tap(id)
    }

    /// As the UI test's dismissMenu: a tap high on the screen, outside the open list, again until the key isn't Open.
    private func dismissPanel(_ id: String) {
        guard let screen = AppHarness.root?.bounds else { return }
        for _ in 0..<3 {
            TouchDriver.tap(at: CGPoint(x: screen.midX, y: screen.height * 0.15))
            if AppHarness.spin(timeout: 2, until: { AXDriver.find(id)?.accessibilityValue != "Open" }) { return }
        }
    }

    /// Opens the panel until `command` is in it: the history is read ahead, and a first open may beat the read.
    @discardableResult
    private func openPanel(until command: String) -> NSObject? {
        guard let key = historyKey() else {
            XCTFail("the history key never showed")
            return nil
        }
        let id = identifier(of: key)
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            press(id)
            if AppHarness.spin(timeout: 3, until: { self.entry(command) != nil }) { return AXDriver.find(id) }
            dismissPanel(id)
            AppHarness.spin(timeout: 1)
        }
        XCTFail("the menu never listed \(command)")
        return nil
    }
}
