import XCTest

/// A few choices are a segmented control, many a menu, and a size a stepper, in Settings, the wizard and the
/// shortcut editor alike (the controls audit's P8, P9 and P10).
final class ControlsChoicesUITests: VoiceMuxUITestCase {
    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    private func launchLookPage(contentSize: String? = nil) {
        app.launchEnvironment["VOICEMUX_UI_TEST_SETUP_START"] = "appearance"
        if let contentSize {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", contentSize]
        }
        launchSimulatorApp()
        XCTAssertTrue(app.staticTexts["setup.header"].waitToExist(timeout: 10), "no wizard")
    }

    private func reveal(_ target: XCUIElement) {
        for _ in 0..<8 where !(target.exists && target.isHittable) {
            app.swipeUp(velocity: .slow)
        }
    }

    /// The columns the preview's grid fits: fewer as each cell grows.
    private func previewColumns() -> Int? {
        let value = element("setup.preview.terminal").value as? String ?? ""
        return Int(value.prefix { $0.isNumber })
    }

    private func waitForColumns(below columns: Int, timeout: TimeInterval = 5) -> Int? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let now = previewColumns(), now < columns { return now }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return nil
    }

    func testTheFontStepperUpdatesThePreview() {
        launchLookPage()
        XCTAssertTrue(element("setup.preview.terminal").waitToExist(timeout: 5), "the preview has no grid")
        let useDefault = app.switches["settings.use-default-font"]
        reveal(useDefault)
        if (useDefault.value as? String) == "1" { useDefault.switches.firstMatch.tap() }
        let increment = app.buttons.matching(
            NSPredicate(format: "identifier == %@ OR label == %@", "settings.font-size.stepper-Increment", "Increment")
        ).firstMatch
        XCTAssertTrue(increment.waitToExist(timeout: 3), "no Font size stepper")

        guard var columns = previewColumns() else { return XCTFail("the preview's grid has no columns") }
        for step in 1...2 {
            increment.tap()
            guard let now = waitForColumns(below: columns) else {
                return XCTFail("step \(step) left the preview at \(columns) columns")
            }
            columns = now
        }
    }

    func testThemePickerFitsAtAX5() {
        launchLookPage(contentSize: "UICTContentSizeCategoryAccessibilityXXXL")
        let theme = element("settings.theme")
        reveal(theme)
        XCTAssertTrue(theme.exists, "no theme picker")
        XCTAssertFalse(app.segmentedControls["settings.theme"].exists, "segments clip at AX5; it should be a menu")
        XCTAssertLessThanOrEqual(theme.frame.maxX, app.windows.firstMatch.frame.maxX + 0.5, "the picker runs off")
    }

    /// On its side the row is wide enough for the segments' ideal width, but at AX5 UIKit then shrinks their
    /// labels far below the text size; the picker is a menu at every accessibility size instead.
    @MainActor
    func testThemePickerIsAMenuOnItsSideAtAX5() {
        // Turned before the launch: turned after it, the page sometimes laid out upright in a landscape window.
        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        launchLookPage(contentSize: "UICTContentSizeCategoryAccessibilityXXXL")
        let primary = app.buttons["setup.primary"]
        let turned = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in primary.frame.width > 3 * primary.frame.height }, object: nil
        )
        guard XCTWaiter().wait(for: [turned], timeout: 10) == .completed else {
            return XCTFail("the page didn't lay out on its side: primary \(primary.frame)")
        }
        let theme = element("settings.theme")
        let window = app.windows.firstMatch
        for _ in 0..<8 where !(theme.exists && window.frame.contains(theme.frame)) {
            let origin = window.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: 300, dy: primary.frame.minY - 8))
                .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: 300, dy: 100)))
        }
        XCTAssertTrue(theme.exists, "no theme picker")
        XCTAssertFalse(app.segmentedControls["settings.theme"].exists, "segments shrink their labels at AX5")
    }

    func testTheShortcutActionIsASegmentedPicker() {
        launchSeededSimulatorTerminal()
        let control = app.buttons["terminal.toolbar-key.0"]
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
        let favorites = app.buttons.matching(identifier: "terminal.shortcuts.tab.favorites").firstMatch
        XCTAssertTrue(favorites.waitToExist(timeout: 3), "no palette")
        favorites.tap()
        app.buttons["terminal.shortcuts.add"].tap()
        XCTAssertTrue(app.navigationBars["New Shortcut"].waitToExist(timeout: 3))

        let action = app.segmentedControls.firstMatch
        XCTAssertTrue(action.waitToExist(timeout: 3), "the Action picker isn't segmented")
        XCTAssertEqual(action.buttons.allElementsBoundByIndex.map { $0.label }, ["Text", "Ctrl", "Key"])
        action.buttons["Ctrl"].tap()
        XCTAssertTrue(action.buttons["Ctrl"].isSelected)
    }
}
