import XCTest

/// At the largest text size, Settings > Shortcuts keeps its rows readable: a collection's glyph grows with the
/// title beside it, as Home's do, rather than staying a speck; and Add Collection's title wraps beside its plus
/// rather than running back under it.
final class ShortcutsListLargestTextUITests: VoiceMuxUITestCase {
    private func openShortcuts() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
        launchSimulatorApp()
        let settings = app.buttons["library.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 20), "no Settings button")
        settings.tap()
        let shortcuts = app.buttons["settings.shortcuts"]
        XCTAssertTrue(app.descendants(matching: .any)["settings.form"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(revealInSettings(shortcuts), "no Shortcuts row")
        shortcuts.tap()
        XCTAssertTrue(app.navigationBars["Shortcuts"].waitForExistence(timeout: 5), "Shortcuts didn't open")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "shortcuts-largest-text"
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testACollectionsGlyphGrowsWithItsTitle() throws {
        openShortcuts()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Shell'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no Shell row")
        let glyph = row.images.firstMatch
        XCTAssertTrue(glyph.exists, "no glyph in the Shell row")
        // Its title is about 50 points tall at this size; at the usual size the glyph is about 20 wide.
        XCTAssertGreaterThanOrEqual(glyph.frame.width, 36, "the glyph stayed small: \(glyph.frame)")
    }

    func testAddCollectionsTitleWrapsBesideItsPlus() throws {
        openShortcuts()
        let add = app.buttons["shortcuts.collections.add"]
        XCTAssertTrue(add.waitForExistence(timeout: 5), "no Add Collection")
        let plus = add.images.firstMatch
        XCTAssertTrue(plus.exists, "no plus")
        // Wrapped beside the plus, the title's lines start right of it, so the button's text is never left of it.
        let texts = add.staticTexts.allElementsBoundByIndex
        XCTAssertFalse(texts.isEmpty, "no title")
        for text in texts {
            XCTAssertGreaterThanOrEqual(
                text.frame.minX, plus.frame.maxX - 1, "the title runs under the plus: \(text.frame), \(plus.frame)"
            )
        }
    }
}
