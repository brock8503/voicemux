import XCTest

/// At the largest text size the Panes level's Split Right and Split Down don't fit their words, so each half shows
/// its icon alone rather than "Spli…", and VoiceOver still reads the whole name.
final class NavigationMenuSplitLargestTextUITests: VoiceMuxUITestCase {
    func testSplitShowsItsIconsAndKeepsItsNamesAtTheLargestText() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"editor","panes":[0,1]}]"#
        launchSeededSimulatorTerminal()
        let title = app.buttons["terminal.navigation.title"]
        XCTAssertTrue(title.waitToExist(timeout: 10))
        title.tap()
        let editor = app.buttons["terminal.navigation.window.editor"]
        XCTAssertTrue(editor.waitToExist(timeout: 3), "no editor row")
        editor.tap()
        let right = app.buttons["terminal.navigation.split-right"]
        let down = app.buttons["terminal.navigation.split-down"]
        XCTAssertTrue(right.waitToExist(timeout: 3), "no Split Right")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "panes-largest-text"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertEqual(right.label, "Split Right")
        XCTAssertEqual(down.label, "Split Down")
        // Each half's own word: "Spli…" would show as a text with a cut label.
        let cut = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Spli' AND label ENDSWITH '…'"))
        XCTAssertEqual(cut.count, 0, "a split word is cut short")
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == 'Split Right'")).count, 0,
                       "Split Right's word shows at the largest text, where it doesn't fit")
    }
}
