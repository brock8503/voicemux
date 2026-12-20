import XCTest

final class ShortcutPaletteUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false

        app = XCUIApplication()
        app.launchEnvironment = [
            "VOICEMUX_UI_TESTING": "1",
            "VOICEMUX_UI_TEST_INPUT_READY": "1",
            "VOICEMUX_DEBUG_SEED_CONNECTION": "1",
            "VOICEMUX_DEBUG_SERVER_NAME": "UI Test Server",
            "VOICEMUX_DEBUG_SERVER_HOST": "example.com",
            "VOICEMUX_DEBUG_SERVER_USERNAME": "tester",
            "VOICEMUX_DEBUG_SERVER_PASSWORD": "password",
            "VOICEMUX_DEBUG_TMUX_SESSION": "ui-test",
        ]
    }

    /// Edit's reorder handle moves a shortcut. It stays here: in the in-app tests (ShortcutPaletteAppTests) a
    /// synthesized drag on the handle moves the row, but the drop never completes.
    func testShortcutSettingsReordersShortcutsInEdit() throws {
        app.launch()

        openTerminal()
        openShortcutPalette()
        app.buttons["terminal.shortcuts.settings"].tap()
        XCTAssertTrue(app.navigationBars["Shortcuts"].waitToExist(timeout: 2))

        app.buttons["Add Collection"].tap()
        XCTAssertTrue(app.navigationBars["New Collection"].waitToExist(timeout: 2))
        enterText("O", in: app.textFields["Name"].firstMatch)
        app.buttons["Save"].tap()
        XCTAssertTrue(shortcutRow(named: "O").waitToExist(timeout: 2))
        shortcutRow(named: "O").tap()
        XCTAssertTrue(app.navigationBars["O"].waitToExist(timeout: 2))

        app.buttons["Add Shortcut"].tap()
        XCTAssertTrue(app.navigationBars["New Shortcut"].waitToExist(timeout: 2))
        enterText("R", in: app.textFields["Title"].firstMatch)
        enterText("h", in: app.textFields["Hint"].firstMatch)
        enterText("x", in: editorActionField())
        app.buttons["Save"].tap()
        XCTAssertTrue(shortcutRow(named: "R").waitToExist(timeout: 2))

        app.buttons["Add Shortcut"].tap()
        enterText("S", in: app.textFields["Title"].firstMatch)
        enterText("z", in: editorActionField())
        app.buttons["Save"].tap()
        XCTAssertTrue(shortcutRow(named: "S").waitToExist(timeout: 2))

        XCTAssertLessThan(shortcutRow(named: "R").frame.midY, shortcutRow(named: "S").frame.midY)
        app.buttons["Edit"].tap()
        dragShortcutRow(named: "R", to: "S")
        app.buttons["Done"].tap()
        XCTAssertGreaterThan(shortcutRow(named: "R").frame.midY, shortcutRow(named: "S").frame.midY)
    }

    func openTerminal() {
        let session = app.descendants(matching: .any)["library.session.resume"].firstMatch
        XCTAssertTrue(session.waitToExist(timeout: 5))
        session.tap()

        XCTAssertTrue(app.buttons["terminal.toolbar-key.0"].waitToExist(timeout: 5))
        // Toolbar keys, including the long press that opens the palette, are
        // enabled only once the terminal accepts input.
        XCTAssertTrue(
            app.descendants(matching: .any)["terminal.input.ready"].waitToExist(timeout: 10)
        )
    }

    func openShortcutPalette() {
        let control = app.buttons["terminal.toolbar-key.0"]
        XCTAssertTrue(control.waitToExist(timeout: 5))
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)

        XCTAssertTrue(app.buttons["terminal.shortcuts.settings"].waitToExist(timeout: 2))
        XCTAssertTrue(app.buttons["terminal.shortcuts.add"].waitToExist(timeout: 2))
    }

    private func enterText(_ text: String, in field: XCUIElement) {
        if !field.waitToExist(timeout: 1) {
            app.collectionViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(field.waitToExist(timeout: 2))
        field.tap()
        var entered = ""
        for character in text {
            entered.append(character)
            field.typeText(String(character))
            XCTAssertTrue(
                waitForValue(field, expected: entered),
                "Expected \(field.label) to contain \(entered)"
            )
        }
    }

    private func editorActionField() -> XCUIElement {
        app.textFields.matching(NSPredicate(format: "identifier MATCHES 'shortcut.editor.(text|control)'")).firstMatch
    }

    private func waitForValue(
        _ field: XCUIElement,
        expected: String,
        timeout: TimeInterval = 5
    ) -> Bool {
        let predicate = NSPredicate { object, _ in
            guard let element = object as? XCUIElement else { return false }
            let value = element.value as? String
            if expected.isEmpty {
                return value == nil || value == "" || value == element.placeholderValue
            }
            return value == expected
        }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: field)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    private func dragShortcutRow(named source: String, to destination: String) {
        // In Edit, iOS names a handle after its row's label, which for a row with no hint is its delete control's,
        // and drops that row's title, so the handles are taken in the rows' order: the source's row is above.
        let handles = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reorder'"))
        XCTAssertTrue(handles.firstMatch.waitToExist(timeout: 2), "No reorder handles")
        let ordered = handles.allElementsBoundByIndex.sorted { $0.frame.minY < $1.frame.minY }
        let sourceHandle = ordered[0]
        let destinationHandle = ordered.count > 1 ? ordered[1] : app.buttons["Reorder \(destination)"]
        XCTAssertTrue(sourceHandle.waitToExist(timeout: 2), "Missing source shortcut \(source)")
        XCTAssertTrue(destinationHandle.waitToExist(timeout: 2), "Missing destination shortcut \(destination)")

        sourceHandle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(
                forDuration: 0.8,
                thenDragTo: destinationHandle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1.25))
            )
    }

    private func shortcutRow(named title: String) -> XCUIElement {
        app.cells.containing(.staticText, identifier: title).firstMatch
    }
}
