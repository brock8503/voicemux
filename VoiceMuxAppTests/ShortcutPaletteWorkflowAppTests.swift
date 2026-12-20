import UIKit
import XCTest
@testable import VoiceMux

/// The palette's and Shortcuts settings' longer workflows: favorites, collections and shortcuts made, edited,
/// reordered, swiped and deleted. Context menus, swipes, drags and Edit's delete controls are touches.
extension ShortcutPaletteAppTests {
    func testShortcutPaletteFavoritesAndSettingsEditWorkflow() {
        AppHarness.launchSeededSimulatorTerminal()
        openShortcutPalette()
        for tab in ["favorites", "collection.shell", "collection.claude", "collection.codex"] {
            XCTAssertTrue(TouchDriver.tap("terminal.shortcuts.tab.\(tab)"), "no \(tab) tab")
        }

        addFavoriteShortcut(title: "/clear", text: "/clear")
        openShortcutPalette()
        XCTAssertNotNil(AXDriver.waitFor("/clear", timeout: 2), "/clear isn't a favorite")

        addFavoriteShortcut(title: "^C", text: "stop")
        openShortcutPalette()
        XCTAssertNotNil(AXDriver.waitFor("/clear", timeout: 2), "/clear went from the favorites")
        XCTAssertNotNil(AXDriver.waitFor("^C", timeout: 2), "^C isn't a favorite")

        XCTAssertTrue(TouchDriver.tap("terminal.shortcuts.settings"))
        XCTAssertNotNil(AXDriver.navigationBar("Shortcuts", timeout: 2))
        dragRow("Shell", onto: "Codex", hold: 0.6)
        XCTAssertNotNil(AXDriver.navigationBar("Shortcuts", timeout: 1), "the drag left Shortcuts")

        XCTAssertTrue(TouchDriver.tap("Edit"))
        XCTAssertTrue(AppHarness.spin(timeout: 2) { !AXDriver.findAll { $0 == "minus.circle.fill" }.isEmpty })
        XCTAssertEqual(AXDriver.findAllByLabel({ $0 == "Done" }).count, 1, "Edit should show one Done")
        XCTAssertGreaterThan(AXDriver.findAllByLabel({ $0.hasPrefix("Reorder") }).count, 0, "no reorder handles")
        dragRow("Shell", onto: "Codex", hold: 0.3)
        deleteInEdit("Shell")
        XCTAssertTrue(AXDriver.waitForAbsence("Shell", timeout: 2), "Delete kept Shell")
        XCTAssertTrue(TouchDriver.tap("Restore Default Collections"))
        XCTAssertNotNil(AXDriver.waitFor("Shell", timeout: 2), "Restore didn't bring Shell back")
    }

    func testShortcutPaletteAddEditFavoriteAndDeleteWorkflow() {
        AppHarness.launchSeededSimulatorTerminal()
        openShortcutPalette()
        addFavoriteShortcut(title: "A", text: "x")

        openShortcutPalette()
        menuAction("Edit", on: "A")
        XCTAssertNotNil(AXDriver.navigationBar("Edit Shortcut", timeout: 2), "Edit didn't open Edit Shortcut")
        XCTAssertEqual(AXDriver.find("shortcut.editor.title")?.accessibilityLabel, "Title")
        XCTAssertEqual(AXDriver.find("shortcut.editor.hint")?.accessibilityLabel, "Hint")
        XCTAssertEqual(AXDriver.find("shortcut.editor.text")?.accessibilityLabel, "Text")
        appendText("2", to: "shortcut.editor.title", expecting: "A2")
        appendText("h", to: "shortcut.editor.hint", expecting: "h")
        appendText("y", to: "shortcut.editor.text", expecting: "xy")
        tap("shortcut.editor.done") { AXDriver.navigationBar("Edit Shortcut") == nil }

        openShortcutPalette()
        menuAction("Remove from Favorites", on: "A2")
        XCTAssertTrue(AXDriver.waitForAbsence("A2", timeout: 1), "A2 stayed in Favorites")

        XCTAssertTrue(TouchDriver.tap("terminal.shortcuts.tab.collection.shell"))
        XCTAssertTrue(isSelected("terminal.shortcuts.tab.collection.shell"), "VoiceOver isn't told the open tab.")
        XCTAssertFalse(isSelected("terminal.shortcuts.tab.favorites"))
        menuAction("Add to Favorites", on: "A2")
        XCTAssertTrue(TouchDriver.tap("terminal.shortcuts.tab.favorites"))
        XCTAssertNotNil(AXDriver.waitFor("A2", timeout: 2), "Add to Favorites didn't add A2")

        menuAction("Delete", on: "A2")
        XCTAssertTrue(TouchDriver.tap("Delete A2"), "no delete confirmation")
        XCTAssertTrue(AXDriver.waitForAbsence("A2", timeout: 2), "Delete kept A2")
    }

    // MARK: - Workflow helpers

    func appendText(_ text: String, to key: String, expecting expected: String, line: UInt = #line) {
        AXDriver.type(text, into: key)
        XCTAssertTrue(waitForText(key, expected), "\(key) isn't \(expected)", line: line)
    }

    /// A touch on `key` until `happened`, up to three: UIKit drops a touch that comes as an alert or the keyboard
    /// is still on its way, and a bar button's touch that closes a sheet has nothing else to wait on.
    @discardableResult
    func tap(_ key: String, until happened: () -> Bool, line: UInt = #line) -> Bool {
        for _ in 0..<3 {
            guard TouchDriver.tap(key) else { return false }
            if AppHarness.spin(timeout: 1.5, until: happened) { return true }
        }
        XCTFail("touches on \(key) never took", line: line)
        return false
    }

    func waitForBarToClose(_ title: String, line: UInt = #line) {
        XCTAssertTrue(
            AppHarness.spin(timeout: 2) { AXDriver.navigationBar(title) == nil }, "\(title) stayed open", line: line
        )
    }

    /// A palette button's context menu, by a long press, and `action` in it.
    func menuAction(_ action: String, on button: String, line: UInt = #line) {
        XCTAssertTrue(TouchDriver.longPress(button, duration: 1.2), line: line)
        XCTAssertTrue(TouchDriver.tap(action, timeout: 3), "\(button)'s menu has no \(action)", line: line)
    }

    func isSelected(_ key: String) -> Bool {
        AXDriver.find(key)?.accessibilityTraits.contains(.selected) ?? false
    }

    /// The list row titled `title`: the widest element labelled with it, alone or before a ", " (its hint, its
    /// count).
    func row(_ title: String) -> NSObject? {
        AXDriver.findAllByLabel { $0 == title || $0.hasPrefix("\(title), ") }
            .max { $0.accessibilityFrame.width < $1.accessibilityFrame.width }
    }

    /// `source`'s row dragged onto `destination`'s: by its reorder handle in Edit, else after a hold (a drag to
    /// reorder), from near its trailing edge either way.
    func dragRow(_ source: String, onto destination: String, hold: TimeInterval, line: UInt = #line) {
        guard AXDriver.waitForSettled(source, timeout: 2) != nil, let from = row(source)?.accessibilityFrame,
              let target = row(destination)?.accessibilityFrame else {
            return XCTFail("no \(source) or \(destination) row to drag", line: line)
        }
        let start = CGPoint(x: from.minX + from.width * 0.92, y: from.midY)
        TouchDriver.drag(from: start, to: CGPoint(x: start.x, y: target.midY), hold: hold, steps: 15, stepDelay: 0.03)
        AppHarness.spin(timeout: 0.5)
    }

    /// In Edit, `title`'s delete control and the Delete it brings.
    func deleteInEdit(_ title: String, line: UInt = #line) {
        guard let frame = row(title)?.accessibilityFrame else { return XCTFail("no \(title) row", line: line) }
        let control = AXDriver.findAll { $0 == "minus.circle.fill" }
            .min { abs($0.accessibilityFrame.midY - frame.midY) < abs($1.accessibilityFrame.midY - frame.midY) }
        guard let control else { return XCTFail("\(title) has no delete control", line: line) }
        let center = CGPoint(x: control.accessibilityFrame.midX, y: control.accessibilityFrame.midY)
        TouchDriver.tap(at: center)
        XCTAssertTrue(TouchDriver.tap("Delete", timeout: 2), "\(title)'s delete control brought no Delete", line: line)
    }
}
