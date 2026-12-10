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
        preview.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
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

    /// Swipes the wizard's page up until `element` is clear of the buttons pinned under it.
    private func scrollTo(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        func isClear() -> Bool {
            element.exists && element.isHittable && element.frame.maxY < primary.frame.minY - 8
        }
        for _ in 0..<6 where !isClear() {
            app.scrollViews.firstMatch.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(isClear(), "\(element.debugDescription) isn't clear of the buttons", file: file, line: line)
    }

    func testMakeItYoursRepaintsThePreviewAndKeepsTheTheme() {
        launch("VOICEMUX_UI_TEST_SETUP_START", "appearance")
        assertHeader("Setup · 4 of 6")

        let latte = element("setup.theme.voicemuxLight")
        scrollTo(latte)
        latte.tap()
        XCTAssertTrue(latte.waitForValue("selected", timeout: 3), "Latte read \(String(describing: latte.value))")
        XCTAssertEqual(element("setup.theme.dracula").value as? String, "")

        let toolbar = element("setup.preview.menu")
        XCTAssertTrue(item("tab", in: toolbar).exists, "the preview's toolbar has no tab to begin with: \(toolbar.debugDescription)")
        let tab = element("setup.keys.tab")
        scrollTo(tab)
        tab.tap()
        XCTAssertTrue(tab.waitForValue("off", timeout: 3), "tab read \(String(describing: tab.value))")
        XCTAssertFalse(item("tab", in: toolbar).exists, "the preview's toolbar still shows tab")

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
        XCTAssertTrue(element("setup.page.terminal.theme").exists)
        primary.tap()
        assertHeader("Terminal · 2 of 3")
        XCTAssertTrue(element("setup.font-size").waitForExistence(timeout: 3))
        primary.tap()
        assertHeader("Terminal · 3 of 3")
        XCTAssertEqual(primary.label, "Done")
        primary.tap()
        XCTAssertTrue(wizard.waitForNonExistence(timeout: 5), "Done didn't close the wizard")
    }
    func testKeyboardWizardsPreviewsFollowEachChange() {
        launch("VOICEMUX_UI_TEST_SETUP_FOCUSED", "keyboard")
        assertHeader("Keyboard & Toolbar · 1 of 3")
        let menu = element("setup.preview.menu")
        XCTAssertTrue(menu.waitForExistence(timeout: 3), "the default toolbar's hist menu isn't open")
        let hist = element("setup.keys.history")
        scrollTo(hist)
        hist.tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 3), "the menu stayed open without a hist key")
        XCTAssertTrue(element("setup.preview.toolbar").exists)

        primary.tap()
        assertHeader("Keyboard & Toolbar · 2 of 3")
        let composer = element("setup.preview.composer")
        XCTAssertFalse(item("tab", in: composer).exists)
        let tab = element("setup.composer.tab")
        scrollTo(tab)
        tab.tap()
        XCTAssertTrue(item("tab", in: composer).waitForExistence(timeout: 3), "the composer preview has no tab")

        primary.tap()
        assertHeader("Keyboard & Toolbar · 3 of 3")
        let limit = element("setup.history-limit")
        scrollTo(limit)
        // SwiftUI names the stepper's buttons after its identifier.
        app.buttons.matching(
            NSPredicate(format: "identifier == %@ OR label == %@", "setup.history-limit-Increment", "Increment")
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
        element("setup.tour.name.agentDots").tap()
        XCTAssertTrue(pager.waitForValue("5 of 5", timeout: 3), "pager read \(String(describing: pager.value))")

        primary.tap()
        assertHeader("Setup · 4 of 6")
    }
}
