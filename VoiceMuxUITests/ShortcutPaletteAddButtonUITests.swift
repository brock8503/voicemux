import XCTest

/// The empty Favorites tab's Add Shortcut button keeps its 176 pt width at the standard text size and grows past it
/// at the largest, where 176 cut the title to "Add S…".
extension ShortcutPaletteUITests {
    func testEmptyFavoritesAddShortcutGrowsAtTheLargestTextSize() {
        let standard = addShortcutWidth(size: "UICTContentSizeCategoryL")
        XCTAssertEqual(standard, 176, accuracy: 1, "Add Shortcut changed width at the standard text size")
        let largest = addShortcutWidth(size: "UICTContentSizeCategoryAccessibilityXXXL")
        XCTAssertGreaterThan(largest, 200, "Add Shortcut stayed too narrow for its title at the largest text size")
        let window = app.windows.firstMatch.frame
        let add = app.buttons["terminal.shortcuts.add"].frame
        XCTAssertTrue(window.contains(add), "Add Shortcut ran off the screen: \(add) in \(window)")
    }

    private func addShortcutWidth(size: String) -> CGFloat {
        app.terminate()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", size]
        app.launch()
        openTerminal()
        openShortcutPalette()
        let button = app.buttons["terminal.shortcuts.add"]
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "add-shortcut-\(size)"
        shot.lifetime = .keepAlways
        add(shot)
        return button.frame.width
    }
}
