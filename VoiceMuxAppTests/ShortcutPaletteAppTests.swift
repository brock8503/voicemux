import UIKit
import XCTest
@testable import VoiceMux

/// The shortcut palette, opened by a long press on the first toolbar key, and the Shortcuts settings and editor it
/// leads to. Toolbar items, palette buttons' context menus and the long press are touches.
@MainActor
final class ShortcutPaletteAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testLongPressControlOpensShortcutPalette() {
        AppHarness.launchSeededSimulatorTerminal()
        openShortcutPalette()

        XCTAssertTrue(TouchDriver.tap("terminal.shortcuts.settings"))
        XCTAssertNotNil(AXDriver.navigationBar("Shortcuts", timeout: 2), "Settings didn't open Shortcuts")
        XCTAssertNil(AXDriver.find("Upload"), "Shortcuts shows the terminal's Upload")
        AppHarness.attachScreenshot("terminal-shortcuts-shared-chrome", to: self)
    }

    func testShortcutCollectionDetailEditUsesNativeControls() {
        AppHarness.launchSeededSimulatorTerminal()
        openShortcutPalette()
        XCTAssertTrue(TouchDriver.tap("terminal.shortcuts.settings"))
        XCTAssertNotNil(AXDriver.navigationBar("Shortcuts", timeout: 2))

        XCTAssertTrue(TouchDriver.tap("Codex"))
        XCTAssertNotNil(AXDriver.navigationBar("Codex", timeout: 2), "Codex didn't open")

        XCTAssertTrue(TouchDriver.tap("Edit"))
        XCTAssertTrue(AppHarness.spin(timeout: 2) { !AXDriver.findAll { $0 == "minus.circle.fill" }.isEmpty })
        XCTAssertEqual(AXDriver.findAllByLabel({ $0 == "Done" }).count, 1, "Edit should show one Done")
        XCTAssertGreaterThan(AXDriver.findAll { $0 == "minus.circle.fill" }.count, 0, "no delete controls")
        XCTAssertGreaterThan(AXDriver.findAllByLabel({ $0.hasPrefix("Reorder") }).count, 0, "no reorder handles")
    }

    /// The empty Favorites tab's Add Shortcut button keeps its 176 pt width at the standard text size and grows
    /// past it at the largest, where 176 cut the title to "Add S…".
    func testEmptyFavoritesAddShortcutGrowsAtTheLargestTextSize() {
        let standard = addShortcutFrame(at: .large)
        XCTAssertEqual(standard.width, 176, accuracy: 1, "Add Shortcut changed width at the standard text size")
        AppHarness.tearDown()
        let largest = addShortcutFrame(at: .accessibilityExtraExtraExtraLarge)
        XCTAssertGreaterThan(largest.width, 200, "Add Shortcut stayed too narrow for its title at the largest size")
        let window = AppHarness.root?.bounds ?? .null
        XCTAssertTrue(window.contains(largest), "Add Shortcut ran off the screen: \(largest) in \(window)")
    }

    /// Edit Shortcut has Done, not Cancel and Save: a change is kept as it is made, and Done over one that can't be
    /// kept asks first (the user's call of 2026-12-14).
    func testEditShortcutKeepsChangesAsMadeAndAsksOverAnEmptyTitle() {
        AppHarness.launchSeededSimulatorTerminal()
        openShortcutPalette()
        addFavoriteShortcut(title: "A", text: "x")

        openShortcutPalette()
        XCTAssertTrue(TouchDriver.longPress("A", duration: 1.2))
        XCTAssertTrue(TouchDriver.tap("Edit", timeout: 3))
        guard AXDriver.navigationBar("Edit Shortcut", timeout: 2) != nil else {
            return XCTFail("Edit didn't open Edit Shortcut")
        }
        XCTAssertFalse(AXDriver.navigationBar("Edit Shortcut", has: "Save"), "Edit Shortcut still has Save")
        XCTAssertFalse(AXDriver.navigationBar("Edit Shortcut", has: "Cancel"), "Edit Shortcut still has Cancel")

        AXDriver.type("2", into: "shortcut.editor.title")
        XCTAssertTrue(waitForText("shortcut.editor.title", "A2"), "the title didn't become A2")
        XCTAssertTrue(AXDriver.tap("shortcut.editor.title.clear", timeout: 2), "the focused title has no clear button")
        XCTAssertTrue(waitForText("shortcut.editor.title", ""), "Clear didn't empty the title")

        tap("shortcut.editor.done") { AXDriver.alert(timeout: 0) != nil }
        XCTAssertTrue(AXDriver.tapAlertAction("Keep Editing"))
        XCTAssertTrue(AppHarness.spin(timeout: 2) { AXDriver.alert(timeout: 0) == nil }, "Keep Editing stayed")
        XCTAssertNotNil(AXDriver.navigationBar("Edit Shortcut", timeout: 1), "Keep Editing closed the editor")

        tap("shortcut.editor.done") { AXDriver.alert(timeout: 0) != nil }
        XCTAssertTrue(AXDriver.tapAlertAction("Discard"))
        XCTAssertTrue(
            AppHarness.spin(timeout: 2) { AXDriver.navigationBar("Edit Shortcut") == nil }, "Discard didn't close it"
        )

        openShortcutPalette()
        XCTAssertNotNil(AXDriver.waitFor("A2", timeout: 2), "the title before it was emptied wasn't kept")
    }

    // MARK: - Helpers

    func openShortcutPalette(line: UInt = #line) {
        XCTAssertTrue(TouchDriver.longPress("terminal.toolbar-key.0", duration: 1.2), line: line)
        XCTAssertNotNil(AXDriver.waitFor("terminal.shortcuts.settings", timeout: 2), "no palette", line: line)
        XCTAssertNotNil(AXDriver.waitFor("terminal.shortcuts.add", timeout: 2), "the palette has no Add", line: line)
    }

    /// A new shortcut in Favorites, through the palette's Add and New Shortcut's Save.
    func addFavoriteShortcut(title: String, text: String, line: UInt = #line) {
        XCTAssertTrue(TouchDriver.tap("terminal.shortcuts.tab.favorites"), line: line)
        XCTAssertTrue(TouchDriver.tap("terminal.shortcuts.add"), line: line)
        XCTAssertNotNil(AXDriver.navigationBar("New Shortcut", timeout: 2), "Add didn't open New Shortcut", line: line)
        AXDriver.type(title, into: "shortcut.editor.title")
        XCTAssertTrue(waitForText("shortcut.editor.title", title), line: line)
        AXDriver.type(text, into: "shortcut.editor.text")
        XCTAssertNotNil(AXDriver.waitFor("\(text)⏎", timeout: 2), "no preview of \(text)", line: line)
        tap("Save", until: { AXDriver.navigationBar("New Shortcut") == nil }, line: line)
    }

    /// Whether `key`'s field comes to hold `expected`, a one-line field or a growing one.
    func waitForText(_ key: String, _ expected: String) -> Bool {
        AppHarness.spin(timeout: 3) {
            guard let input = AXDriver.textInput(key),
                  let all = input.textRange(from: input.beginningOfDocument, to: input.endOfDocument) else {
                return false
            }
            return input.text(in: all) == expected
        }
    }

    private func addShortcutFrame(at size: UIContentSizeCategory) -> CGRect {
        AppHarness.launchSeededSimulatorTerminal(contentSize: size)
        openShortcutPalette()
        guard let add = AXDriver.waitForSettled("terminal.shortcuts.add", timeout: 2) else { return .null }
        AppHarness.attachScreenshot("add-shortcut-\(size.rawValue)", to: self)
        return add.accessibilityFrame
    }
}
