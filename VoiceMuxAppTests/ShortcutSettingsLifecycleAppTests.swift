import UIKit
import XCTest
@testable import VoiceMux

/// A collection and its shortcuts from start to end in Shortcuts settings: made, renamed, filled, edited,
/// favorited, hidden and deleted. Reordering stays in ShortcutPaletteUITests: a synthesized drag on a reorder
/// handle moves the row, but the drop never completes in-process.
extension ShortcutPaletteAppTests {
    func testShortcutSettingsCollectionAndShortcutLifecycle() {
        AppHarness.launchSeededSimulatorTerminal()
        openShortcutPalette()
        XCTAssertTrue(TouchDriver.tap("terminal.shortcuts.settings"))
        XCTAssertNotNil(AXDriver.navigationBar("Shortcuts", timeout: 2))

        makeAndRenameCollection()
        addShortcut(title: "R", hint: "h", text: "x")
        XCTAssertNotNil(AXDriver.waitFor("h", timeout: 2), "R's hint isn't shown")
        addShortcut(title: "S", hint: nil, text: "z")

        XCTAssertTrue(TouchDriver.tap("R"))
        XCTAssertNotNil(AXDriver.navigationBar("Edit Shortcut", timeout: 2), "R didn't open Edit Shortcut")
        appendText("2", to: "shortcut.editor.title", expecting: "R2")
        appendText("2", to: "shortcut.editor.hint", expecting: "h2")
        appendText("y", to: "shortcut.editor.text", expecting: "xy")
        XCTAssertTrue(AXDriver.tap("Auto-send Enter"))
        tap("shortcut.editor.done") { AXDriver.navigationBar("Edit Shortcut") == nil }
        XCTAssertNil(row("R"), "R kept its old title")
        XCTAssertNotNil(AXDriver.waitFor("R2", timeout: 2), "no R2")
        XCTAssertNotNil(AXDriver.find("h2"), "no h2")

        swipeAction("Favorite", on: "R2", leading: true)
        XCTAssertTrue(AppHarness.spin(timeout: 2) { hasMark("Favorite", on: "R2") }, "Favorite left no star")
        swipeAction("Unfavorite", on: "R2", leading: true)
        XCTAssertTrue(AppHarness.spin(timeout: 2) { !hasMark("Favorite", on: "R2") }, "Unfavorite kept the star")

        swipeAction("Hide", on: "R2", leading: false)
        XCTAssertTrue(AppHarness.spin(timeout: 2) { hasMark("Hidden", on: "R2") }, "Hide left no mark")
        swipeAction("Show", on: "R2", leading: false)
        XCTAssertTrue(AppHarness.spin(timeout: 2) { !hasMark("Hidden", on: "R2") }, "Show kept the mark")

        swipeAction("Delete", on: "R2", leading: false)
        XCTAssertTrue(AppHarness.spin(timeout: 2) { row("R2") == nil }, "Delete kept R2")
    }

    // MARK: - Lifecycle helpers

    private func makeAndRenameCollection() {
        XCTAssertTrue(TouchDriver.tap("Add Collection"))
        XCTAssertNotNil(AXDriver.navigationBar("New Collection", timeout: 2), "no New Collection")
        XCTAssertFalse(AXDriver.find("Save").map(AXDriver.isEnabled) ?? true, "Save is on with no name")
        AXDriver.type("O", into: "shortcut.collection.editor.name")
        XCTAssertTrue(AppHarness.spin(timeout: 2) { AXDriver.find("Save").map(AXDriver.isEnabled) ?? false })
        XCTAssertTrue(TouchDriver.tap("terminal"), "no terminal icon")
        tap("Save") { AXDriver.navigationBar("New Collection") == nil }
        XCTAssertNotNil(AXDriver.waitFor("O", timeout: 2), "no O collection")

        XCTAssertTrue(TouchDriver.tap("O"))
        XCTAssertNotNil(AXDriver.navigationBar("O", timeout: 2), "O didn't open")
        XCTAssertTrue(TouchDriver.tap("Collection Actions"))
        XCTAssertTrue(TouchDriver.tap("Rename Collection", timeout: 3))
        XCTAssertNotNil(AXDriver.navigationBar("Edit Collection", timeout: 2), "no Edit Collection")
        appendText("2", to: "shortcut.collection.editor.name", expecting: "O2")
        XCTAssertFalse(AXDriver.navigationBar("Edit Collection", has: "Save"), "Edit Collection still has Save")
        tap("shortcut.editor.done") { AXDriver.navigationBar("Edit Collection") == nil }
        XCTAssertNotNil(AXDriver.navigationBar("O2", timeout: 2), "the rename didn't take")
    }

    private func addShortcut(title: String, hint: String?, text: String, line: UInt = #line) {
        XCTAssertTrue(TouchDriver.tap("Add Shortcut"), line: line)
        XCTAssertNotNil(AXDriver.navigationBar("New Shortcut", timeout: 2), "no New Shortcut", line: line)
        appendText(title, to: "shortcut.editor.title", expecting: title, line: line)
        if let hint { appendText(hint, to: "shortcut.editor.hint", expecting: hint, line: line) }
        appendText(text, to: "shortcut.editor.text", expecting: text, line: line)
        tap("Save", until: { AXDriver.navigationBar("New Shortcut") == nil }, line: line)
        XCTAssertNotNil(AXDriver.waitFor(title, timeout: 2), "no \(title) row", line: line)
    }

    /// `title`'s row across the list: a row with a hint is two labels, the title's as wide as its text, so the
    /// row's width is the Add Shortcut row's below it.
    private func rowFrame(_ title: String) -> CGRect? {
        guard let label = row(title)?.accessibilityFrame else { return nil }
        guard let list = AXDriver.find("shortcuts.shortcuts.add")?.accessibilityFrame else { return label }
        return CGRect(x: list.minX, y: label.midY - list.height / 2, width: list.width, height: list.height)
    }

    /// A swipe that stops at `title`'s actions, from its leading or trailing edge, and a touch on `action`.
    private func swipeAction(_ action: String, on title: String, leading: Bool, line: UInt = #line) {
        guard let frame = rowFrame(title) else { return XCTFail("no \(title) row", line: line) }
        let start = leading ? frame.minX + frame.width * 0.1 : frame.minX + frame.width * 0.9
        TouchDriver.drag(
            from: CGPoint(x: start, y: frame.midY), to: CGPoint(x: frame.midX, y: frame.midY), steps: 20,
            stepDelay: 0.02
        )
        XCTAssertTrue(TouchDriver.tap(action, timeout: 2), "\(title)'s swipe has no \(action)", line: line)
    }

    /// Whether an element labelled `mark` (a star, an eye) sits on `title`'s row: not a swipe's button of that
    /// name, which can still be sliding away.
    private func hasMark(_ mark: String, on title: String) -> Bool {
        guard let frame = rowFrame(title) else { return false }
        return AXDriver.findAllByLabel { $0 == mark }.contains {
            !$0.accessibilityTraits.contains(.button) && frame.contains($0.accessibilityFrame.center)
        }
    }
}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}
