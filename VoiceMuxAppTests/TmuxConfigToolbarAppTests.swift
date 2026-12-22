import UIKit
import XCTest
@testable import VoiceMux

/// The tmux config's collections in the shortcut palette and its menus on the toolbar, over the simulated tmux
/// server through the real controller and transport, pressed by touch where the UI tests press. Replaces
/// TmuxConfigToolbarUITests' testPaletteTmuxCollectionRunsItsAlias, testPaletteAliasShowsWhatItSends,
/// testDuplicateToIPhoneCopiesWithoutOpeningTheAliasList, testTmuxMenuChevronTurnsUpWhileOpen and
/// testTmuxMenuOpensAboveTheKeyboard.
@MainActor
final class TmuxConfigToolbarAppTests: XCTestCase {
    private static let gitMenu = [
        "@voicemux-toolbar-default": "esc @git",
        "@voicemux-menu-git": #"label=git items="@status - @diff""#,
        "@voicemux-alias-status": #"label=status send="git status{Enter}""#,
        "@voicemux-alias-diff": #"label=diff send="git diff{Enter}""#
    ]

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

    /// The palette, as the UI tests open it: key 0 held 1.2 s (a toolbar key's hold is a gesture: a real touch).
    private func holdKeyZero(line: UInt = #line) {
        XCTAssertNotNil(AXDriver.waitForSettled("terminal.toolbar-key.0", timeout: 10), "no key 0", line: line)
        XCTAssertTrue(TouchDriver.longPress("terminal.toolbar-key.0", duration: 1.2), line: line)
    }

    private func waitForValue(of key: String, _ expected: String, _ message: String, line: UInt = #line) {
        let matches = AppHarness.spin(timeout: 3) { (AXDriver.find(key)?.accessibilityValue ?? "") == expected }
        let value = AXDriver.find(key)?.accessibilityValue
        XCTAssertTrue(matches, "\(message); value \(String(describing: value))", line: line)
    }

    /// XCUITest's isHittable for `key`: a hit test at its point lands on it. SwiftUI merges the tmux row's two
    /// buttons into one node whose identifier joins theirs with "-", and the hit test returns that node.
    private func isHittable(_ key: String) -> Bool {
        guard let element = AXDriver.find(key) else { return false }
        if AXDriver.isHittable(element) { return true }
        let point = element.accessibilityActivationPoint
        for window in AppHarness.touchableWindows {
            guard let hit = window.accessibilityHitTest(window.convert(point, from: nil), event: nil) as? NSObject
            else { continue }
            // SwiftUI's nodes answer accessibilityIdentifier without declaring UIAccessibilityIdentification.
            let selector = NSSelectorFromString("accessibilityIdentifier")
            let id = hit.responds(to: selector) ? hit.perform(selector)?.takeUnretainedValue() as? String : nil
            return (id ?? "").components(separatedBy: "-").contains(key)
        }
        return false
    }

    /// The list rows that show a title starting `title`, each once however SwiftUI splits its texts.
    private func rows(titled title: String) -> Int {
        guard let root = AppHarness.root else { return 0 }
        var cells: [UIView] = []
        func walk(_ view: UIView) {
            if view is UICollectionViewCell || view is UITableViewCell {
                if !view.isHidden { cells.append(view) }
                return
            }
            view.subviews.forEach(walk)
        }
        walk(root)
        return cells.filter { cell in AXDriver.labels(inside: cell).contains { $0.hasPrefix(title) } }.count
    }

    /// The server's collections are tabs in the shortcut palette, after Favorites; an alias there sends as one on
    /// the toolbar does.
    func testPaletteTmuxCollectionRunsItsAlias() {
        launch(["@voicemux-alias-x": #"label=hi send="hi{Enter}""#, "@voicemux-collection-c": "title=Claude items=@x"])
        holdKeyZero()
        XCTAssertTrue(
            AXDriver.tap("terminal.shortcuts.tab.tmux.c", timeout: 10), "the palette has no tab for tmux's collection"
        )
        guard let alias = AXDriver.waitFor("terminal.shortcuts.alias.x", timeout: 5) else {
            return XCTFail("the tmux tab doesn't show its alias")
        }
        XCTAssertEqual(alias.accessibilityLabel, "hi")
        AppHarness.attachScreenshot("palette-tmux-collection", to: self)

        XCTAssertTrue(AXDriver.tap("terminal.shortcuts.alias.x"))
        let ran = AppHarness.spin(timeout: 5) { self.sent == #"hi\r"# }
        XCTAssertTrue(ran, "tmux received \(sent), not hi\\r")
        XCTAssertTrue(
            AXDriver.waitForAbsence("terminal.shortcuts.settings", timeout: 5),
            "the palette stays open after the alias sent"
        )
    }

    /// Touching and holding an alias in the palette offers what it sends; the detail shows its text as written.
    func testPaletteAliasShowsWhatItSends() {
        launch(["@voicemux-alias-x": #"label=hi send="hi{Enter}""#, "@voicemux-collection-c": "title=Claude items=@x"])
        holdKeyZero()
        XCTAssertTrue(AXDriver.tap("terminal.shortcuts.tab.tmux.c", timeout: 10))
        XCTAssertNotNil(AXDriver.waitForSettled("terminal.shortcuts.alias.x", timeout: 5))
        // The tile's actions are a context menu: a held touch, then a touch on its row.
        XCTAssertTrue(TouchDriver.longPress("terminal.shortcuts.alias.x", duration: 1.2))
        XCTAssertNotNil(
            AXDriver.waitForSettled("Show What It Sends", timeout: 5), "no Show What It Sends in the context menu"
        )
        XCTAssertTrue(TouchDriver.tap("Show What It Sends"))

        guard let text = AXDriver.waitFor("tmuxAlias.text", timeout: 5) else {
            return XCTFail("the alias detail didn't open")
        }
        XCTAssertEqual(text.accessibilityLabel, "hi{Enter}")
        AppHarness.attachScreenshot("palette-alias-detail", to: self)
        // Done is a toolbar item: a real touch.
        XCTAssertNotNil(AXDriver.waitForSettled("tmuxAlias.done", timeout: 3))
        XCTAssertTrue(TouchDriver.tap("tmuxAlias.done"))
        XCTAssertTrue(AXDriver.waitForAbsence("tmuxAlias.text", timeout: 5), "Done left the detail up")
        XCTAssertEqual(sent, "", "showing the alias sent nothing")
    }

    /// Duplicate to iPhone on a "From tmux" row in shortcut settings copies the collection and says so, without
    /// opening the row's alias list; tapping the row itself opens it.
    func testDuplicateToIPhoneCopiesWithoutOpeningTheAliasList() {
        launch([
            "@voicemux-alias-x": #"label=hi send="hi{Enter}""#,
            "@voicemux-collection-c": #"title="Tmux Picks" items=@x"#
        ])
        holdKeyZero()
        XCTAssertNotNil(AXDriver.waitFor("terminal.shortcuts.tab.tmux.c", timeout: 10))
        XCTAssertTrue(AXDriver.tap("terminal.shortcuts.settings"))

        XCTAssertNotNil(
            AXDriver.waitForSettled("terminal.shortcuts.tmux.duplicate.c", timeout: 5),
            "no Duplicate to iPhone on the tmux row"
        )
        let before = rows(titled: "Tmux Picks")
        // Where a touch on the row's borderless button lands is what's checked: a real touch.
        XCTAssertTrue(TouchDriver.tap("terminal.shortcuts.tmux.duplicate.c"))

        XCTAssertNotNil(AXDriver.waitFor("Copied 1 alias to Tmux Picks.", timeout: 5), "no duplicate note")
        let copied = AppHarness.spin(timeout: 3) { self.rows(titled: "Tmux Picks") == before + 1 }
        XCTAssertTrue(copied, "no device copy in Collections (\(before) then \(rows(titled: "Tmux Picks")))")
        XCTAssertNil(AXDriver.find("tmuxAliases.alias.x"), "the alias list opened")
        XCTAssertTrue(isHittable("terminal.shortcuts.tmux.duplicate.c"), "shortcut settings stayed on screen")
        AppHarness.attachScreenshot("shortcut-settings-duplicated", to: self)

        XCTAssertNotNil(AXDriver.waitForSettled("terminal.shortcuts.tmux.collection.c", timeout: 3))
        XCTAssertTrue(TouchDriver.tap("terminal.shortcuts.tmux.collection.c"))
        XCTAssertNotNil(AXDriver.waitFor("tmuxAliases.alias.x", timeout: 5), "the row didn't open its aliases")
    }

    /// With the software keyboard up, both menu buttons must be reachable above it. A touch on diff sends
    /// exactly its alias to the simulated server, not the other entry or extra input.
    func testTmuxMenuOpensAboveTheKeyboard() {
        launch(Self.gitMenu)
        defer { AppHarness.root?.endEditing(true) }
        Sched2.button("terminal.toolbar-key.0", timeout: 15)
        let key = "terminal.toolbar-key.1"
        guard Sched2.button(key, timeout: 10) != nil else { return }
        let labelled = AppHarness.spin(timeout: 10) { AXDriver.find(key)?.accessibilityLabel == "git" }
        XCTAssertTrue(labelled, "the toolbar has no git menu")
        guard let toggle = Sched2.button("terminal.keyboard", timeout: 5) else { return }
        if toggle.accessibilityLabel == "Show keyboard controls" { XCTAssertTrue(TouchDriver.tap("terminal.keyboard")) }
        guard KeyboardDriver.waitForShown(timeout: 8) != nil else { return }
        continuePastKeyboardTutorial()

        XCTAssertTrue(TouchDriver.tap(key))
        guard let diff = AXDriver.waitForSettled("\(key).entry.2", timeout: 5) else {
            return XCTFail("the menu didn't open")
        }
        guard let keyboard = KeyboardDriver.frame, KeyboardDriver.isSoftwareKeyboard(keyboard) else {
            return XCTFail("opening the menu put the keyboard away")
        }
        for (index, label) in [(0, "status"), (2, "diff")] {
            guard let entry = Sched2.button("\(key).entry.\(index)", timeout: 0) else { continue }
            XCTAssertEqual(entry.accessibilityLabel, label, "\(label) isn't in the menu")
            XCTAssertTrue(AppHarness.root?.bounds.contains(entry.accessibilityFrame) == true, "\(label) is off screen")
            XCTAssertTrue(AXDriver.isHittable(entry), "\(label) can't be tapped")
            XCTAssertLessThanOrEqual(entry.accessibilityFrame.maxY, keyboard.minY, "\(label) draws under the keyboard")
        }
        AppHarness.attachScreenshot("toolbar-menu-over-keyboard", to: self)
        let frame = diff.accessibilityFrame
        TouchDriver.tap(at: CGPoint(x: frame.midX, y: frame.midY))
        let ran = AppHarness.spin(timeout: 5) { self.sent == #"git diff\r"# }
        XCTAssertTrue(ran, "tmux received \(sent), not git diff\\r")
    }

    private func continuePastKeyboardTutorial() {
        guard let button = AXDriver.waitForSettled("Continue", timeout: 1), Sched2.isButton(button) else { return }
        let selector = NSSelectorFromString("accessibilityIdentifier")
        let id = button.responds(to: selector) ? button.perform(selector)?.takeUnretainedValue() as? String : nil
        guard id?.hasPrefix("setup.") != true else { return }
        let frame = button.accessibilityFrame
        TouchDriver.tap(at: CGPoint(x: frame.midX, y: frame.midY))
    }

    /// A tmux menu's chevron turns up while its dropdown is open: VoiceOver reads the key as "Open" then, and as
    /// nothing once a pick or a tap outside closes it.
    func testTmuxMenuChevronTurnsUpWhileOpen() {
        launch(Self.gitMenu)
        let key = "terminal.toolbar-key.1"
        let labelled = AppHarness.spin(timeout: 10) { AXDriver.find(key)?.accessibilityLabel == "git" }
        XCTAssertTrue(labelled, "the toolbar has no git menu")
        XCTAssertEqual(AXDriver.find(key)?.accessibilityValue ?? "", "", "the closed menu reads as open")

        // A UIKit menu button opens its menu on a touch: a real one.
        XCTAssertNotNil(AXDriver.waitForSettled(key, timeout: 3))
        XCTAssertTrue(TouchDriver.tap(key))
        XCTAssertNotNil(AXDriver.waitForSettled("diff", timeout: 5), "the menu didn't open")
        waitForValue(of: key, "Open", "the chevron didn't turn up while the menu is open")
        XCTAssertEqual(Sched2.button("\(key).entry.0")?.accessibilityLabel, "status", "the status entry is missing")
        XCTAssertEqual(
            AXDriver.find("\(key).entry.2")?.accessibilityLabel, "diff", "the entry isn't found by its identifier"
        )
        AppHarness.attachScreenshot("toolbar-menu-chevron-open", to: self)

        XCTAssertTrue(TouchDriver.tap("\(key).entry.2"))
        let ran = AppHarness.spin(timeout: 5) { self.sent == #"git diff\r"# }
        XCTAssertTrue(ran, "tmux received \(sent), not git diff\\r")
        waitForValue(of: key, "", "the chevron didn't turn back after a pick")

        XCTAssertNotNil(AXDriver.waitForSettled(key, timeout: 3))
        XCTAssertTrue(TouchDriver.tap(key))
        XCTAssertNotNil(AXDriver.waitForSettled("diff", timeout: 5), "the menu didn't open again")
        waitForValue(of: key, "Open", "the chevron didn't turn up the second time")
        guard let screen = AXDriver.find("terminal.screen")?.accessibilityFrame else {
            return XCTFail("no terminal screen")
        }
        TouchDriver.tap(at: CGPoint(x: screen.midX, y: screen.minY + screen.height * 0.15))
        XCTAssertTrue(AXDriver.waitForAbsence("diff", timeout: 5), "a tap outside didn't close the menu")
        waitForValue(of: key, "", "the chevron didn't turn back after a tap outside")
    }
}
