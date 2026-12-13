import XCTest

/// Setup's Make it yours step, the Tour, and the focused Terminal and Keyboard & Toolbar wizards: each control
/// changes the setting at once and the previews redraw.
final class SetupLookUITests: VoiceMuxUITestCase {
    private var wizard: XCUIElement { app.descendants(matching: .any)["setup.wizard"].firstMatch }
    private var header: XCUIElement { app.staticTexts["setup.header"] }
    private var primary: XCUIElement { app.buttons["setup.primary"] }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    /// An item in `preview` labelled `label`, whatever its element type.
    private func item(_ label: String, in preview: XCUIElement) -> XCUIElement {
        // A preview's keys are one element, its value naming them: "ctrl, esc, alt".
        let named = NSPredicate(format: "value MATCHES %@", "(.*, )?\\Q\(label)\\E(, .*)?")
        return preview.descendants(matching: .any).matching(named).firstMatch
    }

    private func launch(_ key: String, _ value: String) {
        app.launchEnvironment["VOICEMUX_UI_TEST_THEME"] = "dracula"
        app.launchEnvironment[key] = value
        launchSimulatorApp()
        XCTAssertTrue(header.waitForExistence(timeout: 10), "no wizard")
    }

    private func assertHeader(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(header.waitForLabel(containing: label, timeout: 3), "header read \(header.label)", file: file, line: line)
    }

    /// The page's scrolling view: a Form's collection view, or the frame's scroll view.
    private var page: XCUIElement {
        app.collectionViews.firstMatch.exists ? app.collectionViews.firstMatch : app.scrollViews.firstMatch
    }

    /// Deletes a Form row with Settings' swipe to delete.
    private func swipeToDelete(_ row: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        scrollTo(row, file: file, line: line)
        row.swipeLeft()
        let delete = app.buttons["Delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 3), "no Delete", file: file, line: line)
        delete.tap()
    }

    /// Swipes the wizard's page up until `element` is clear of the buttons pinned under it.
    private func scrollTo(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        func isClear() -> Bool {
            element.exists && element.isHittable && element.frame.maxY < primary.frame.minY - 8
        }
        for _ in 0..<8 where !isClear() {
            page.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(isClear(), "\(element.debugDescription) isn't clear of the buttons", file: file, line: line)
    }

    func testMakeItYoursRepaintsThePreviewAndKeepsTheTheme() {
        launch("VOICEMUX_UI_TEST_SETUP_START", "appearance")
        assertHeader("Setup · 4 of 6")

        // Settings' own theme picker.
        let latte = element("settings.theme").buttons["Latte"]
        scrollTo(latte)
        latte.tap()
        XCTAssertTrue(latte.waitForSelection(timeout: 3), "Latte isn't selected")

        let toolbar = element("setup.preview.menu")
        page.swipeDown(velocity: .fast)
        XCTAssertTrue(item("tab", in: toolbar).waitForExistence(timeout: 3), "the preview's toolbar has no tab to begin with")
        // Settings' toolbar keys list: tab is the fifth default key.
        swipeToDelete(element("settings.toolbar-keys.slot.4"))
        XCTAssertTrue(item("tab", in: toolbar).waitForNonExistence(timeout: 3), "the preview's toolbar still shows tab")

        primary.tap()
        assertHeader("Setup · 5 of 6")
        app.buttons["setup.skip"].tap()
        XCTAssertTrue(element("setup.page.done").waitForExistence(timeout: 5))
        primary.tap()
        XCTAssertTrue(wizard.waitForNonExistence(timeout: 5), "Done didn't close the wizard")

        XCTAssertTrue(app.buttons["library.settings"].waitForExistence(timeout: 5))
        app.buttons["library.settings"].tap()
        let latteName = app.staticTexts["Catppuccin Latte"]
        for _ in 0..<8 where !latteName.exists {
            app.swipeUp()
        }
        XCTAssertTrue(latteName.exists, "Settings' theme isn't Catppuccin Latte")
    }

    func testTerminalWizardWalksItsThreePagesAndCloses() {
        launch("VOICEMUX_UI_TEST_SETUP_FOCUSED", "terminal")
        assertHeader("Terminal · 1 of 3")
        XCTAssertTrue(element("settings.theme").waitForExistence(timeout: 3))
        primary.tap()
        assertHeader("Terminal · 2 of 3")
        XCTAssertTrue(element("settings.use-default-font").waitForExistence(timeout: 3))
        primary.tap()
        assertHeader("Terminal · 3 of 3")
        XCTAssertTrue(element("settings.terminal-width").waitForExistence(timeout: 3))
        XCTAssertEqual(primary.label, "Done")
        primary.tap()
        XCTAssertTrue(wizard.waitForNonExistence(timeout: 5), "Done didn't close the wizard")
    }

    func testKeyboardWizardsPreviewsFollowEachChange() {
        launch("VOICEMUX_UI_TEST_SETUP_FOCUSED", "keyboard")
        assertHeader("Keyboard & Toolbar · 1 of 3")
        let menu = element("setup.preview.menu")
        XCTAssertTrue(menu.waitForExistence(timeout: 3), "the default toolbar's hist menu isn't open")
        // hist is the sixth default key.
        swipeToDelete(element("settings.toolbar-keys.slot.5"))
        XCTAssertTrue(menu.waitForNonExistence(timeout: 3), "the menu stayed open without a hist key")

        primary.tap()
        assertHeader("Keyboard & Toolbar · 2 of 3")
        let composer = element("setup.preview.composer")
        XCTAssertTrue(composer.waitForExistence(timeout: 3))
        XCTAssertFalse(item("tab", in: composer).exists)
        // Settings' composer row list: Add pushes the list of keys.
        let add = element("settings.inputs.composer.base.add")
        scrollTo(add)
        add.tap()
        let tab = element("settings.inputs.add.key.tab")
        XCTAssertTrue(tab.waitForExistence(timeout: 3), "Add didn't push the keys")
        tab.tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 3), "didn't come back to the page")
        XCTAssertTrue(item("tab", in: composer).waitForExistence(timeout: 3), "the composer preview has no tab")

        primary.tap()
        assertHeader("Keyboard & Toolbar · 3 of 3")
        let stepper = element("settings.shellHistoryLimit")
        scrollTo(stepper)
        app.buttons.matching(
            NSPredicate(format: "identifier == %@ OR label == %@", "settings.shellHistoryLimit-Increment", "Increment")
        ).firstMatch.tap()
        let header = element("setup.preview.menu.header")
        XCTAssertTrue(header.waitForLabel(containing: "last 60", timeout: 3), "header read \(header.label)")

        XCTAssertEqual(primary.label, "Done")
        primary.tap()
        XCTAssertTrue(wizard.waitForNonExistence(timeout: 5), "Done didn't close the wizard")
    }

    func testTourCardsSwipeAndTheComposerCardSends() {
        launch("VOICEMUX_UI_TEST_SETUP_START", "tour")
        assertHeader("Setup · 3 of 6")
        let pager = element("setup.tour.pager")
        XCTAssertTrue(pager.waitForExistence(timeout: 3))
        XCTAssertEqual(pager.value as? String, "1 of 5")

        element("setup.tour.composer.send").tap()
        XCTAssertTrue(app.staticTexts["[main 3f2a1c9] fix login"].waitForExistence(timeout: 3), "the composer card didn't send")

        element("setup.tour.card.composer").swipeLeft()
        XCTAssertTrue(pager.waitForValue("2 of 5", timeout: 3), "pager read \(String(describing: pager.value))")
        element("setup.tour.card.voice").swipeLeft()
        XCTAssertTrue(pager.waitForValue("3 of 5", timeout: 3), "pager read \(String(describing: pager.value))")

        primary.tap()
        assertHeader("Setup · 4 of 6")
    }

    /// The Look step's previews are pictures of the toolbar and composer: their keys aren't each a tiny control.
    func testTheLookPreviewsKeysAreNotTinyControls() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_SETUP_START"] = "appearance"
        launchSimulatorApp()
        XCTAssertTrue(app.staticTexts["setup.header"].waitForExistence(timeout: 10), "no wizard")
        for _ in 0..<2 { app.swipeUp(velocity: .slow) }
        let keys = app.descendants(matching: .any)["setup.preview.toolbar.keys"].firstMatch
        XCTAssertTrue(keys.waitForExistence(timeout: 3), "the toolbar preview's keys aren't one element")
        XCTAssertTrue((keys.value as? String ?? "").contains("esc"), "the keys read \(keys.value ?? "nil")")

        let small = TinyPreviewElements()
        try app.performAccessibilityAudit(for: .hitRegion) { issue in
            let identifier = issue.element?.identifier ?? ""
            if identifier.hasPrefix("setup.preview") { small.identifiers.append(identifier) }
            return true
        }
        XCTAssertEqual(small.identifiers, [], "tiny preview elements: \(small.identifiers)")
    }
}

/// The audit's handler is Sendable; it fills this from the main thread the test runs on.
private final class TinyPreviewElements: @unchecked Sendable {
    var identifiers: [String] = []
}

private extension XCUIElement {
    func waitForSelection(timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: self)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }
}
