import XCTest

/// Edit Shortcut has Done, not Cancel and Save: a change is kept as it is made, and Done over one that can't be
/// kept asks first (the user's call of 2026-12-14). New Shortcut keeps Cancel and Save.
extension ShortcutPaletteUITests {
    func testEditShortcutKeepsChangesAsMadeAndAsksOverAnEmptyTitle() throws {
        app.launch()
        openTerminal()
        openShortcutPalette()
        addFavoriteShortcut(title: "A", text: "x")

        openShortcutPalette()
        let original = app.buttons["A"]
        XCTAssertTrue(original.waitToExist(timeout: 2))
        openContextMenu(for: original)
        app.buttons["Edit"].tap()
        XCTAssertTrue(app.navigationBars["Edit Shortcut"].waitToExist(timeout: 2))
        XCTAssertFalse(app.buttons["Save"].exists, "Edit Shortcut still has Save")
        XCTAssertFalse(app.buttons["Cancel"].exists, "Edit Shortcut still has Cancel")

        let title = app.textFields["Title"].firstMatch
        appendText("2", to: title, expecting: "A2")
        let clear = app.buttons["shortcut.editor.title.clear"]
        XCTAssertTrue(clear.waitToExist(timeout: 2), "the focused title has no clear button")
        clear.tap()
        app.buttons["shortcut.editor.done"].tap()
        let keepEditing = app.buttons["shortcut.editor.keep-editing"].firstMatch
        XCTAssertTrue(keepEditing.waitToExist(timeout: 3), "Done over an empty title didn't ask")
        keepEditing.tap()
        XCTAssertTrue(app.navigationBars["Edit Shortcut"].exists, "Keep Editing closed the editor")

        app.buttons["shortcut.editor.done"].tap()
        let discard = app.buttons["shortcut.editor.discard"].firstMatch
        XCTAssertTrue(discard.waitToExist(timeout: 3), "Done again didn't ask")
        discard.tap()
        XCTAssertTrue(app.navigationBars["Edit Shortcut"].waitToDisappear(timeout: 2), "Discard didn't close it")

        openShortcutPalette()
        XCTAssertTrue(app.buttons["A2"].waitToExist(timeout: 2), "the title before it was emptied wasn't kept")
    }
}
