import XCTest

/// At the largest text size, History uses the room it has below it: its rows, Flip included, fit on screen
/// without a scroll instead of stopping at the list's usual height.
final class HistoryMenuLargestTextUITests: VoiceMuxUITestCase {
    private let windows =
        #"[{"id":0,"index":0,"name":"editor","panes":[0,1]},{"id":1,"index":1,"name":"logs","panes":[2]},"#
        + #"{"id":2,"index":2,"name":"build","panes":[3]}]"#
    private let places =
        #"[{"index":0,"name":"editor"},{"index":1,"name":"logs"},{"index":2,"name":"build"},"#
        + #"{"session":"api","index":3,"name":"server","agents":["1","2"]},"#
        + #"{"session":"ops","index":0,"name":"deploy","stale":true}]"#

    func testHistoryShowsEveryRowAndFlipWithoutAScroll() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = windows
        app.launchEnvironment["VOICEMUX_UI_TEST_HISTORY"] = places
        launchSeededSimulatorTerminal()
        let title = app.buttons["terminal.navigation.title"]
        XCTAssertTrue(title.waitToExist(timeout: 10))
        let onEditor = NSPredicate { _, _ in title.label.hasSuffix("editor") }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: onEditor, object: nil)], timeout: 5),
                       .completed, "not on editor: \(title.label)")
        app.buttons["terminal.navigation"].tap()
        let menu = app.descendants(matching: .any)["terminal.navigation.menu"]
        XCTAssertTrue(menu.waitToExist(timeout: 3), "the button didn't open the menu")
        let flip = app.buttons["terminal.navigation.flip"]
        XCTAssertTrue(flip.waitToExist(timeout: 3), "no Flip")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "history-largest-text"
        shot.lifetime = .keepAlways
        add(shot)
        for name in ["logs", "build", "server", "deploy"] {
            let row = app.buttons["terminal.navigation.history.\(name)"]
            XCTAssertLessThanOrEqual(row.frame.maxY, menu.frame.maxY + 0.5, "\(name) is below the menu: \(row.frame)")
        }
        XCTAssertLessThanOrEqual(flip.frame.maxY, menu.frame.maxY + 0.5,
                                 "Flip is below the menu, behind a scroll: \(flip.frame) in \(menu.frame)")
    }
}
