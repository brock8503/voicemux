import XCTest

/// The navigation button opens History: the windows the user was in before, newest first, without the one on screen.
/// Each row's arrow, the row and its chevron go to that window; a swipe left opens Edit, the window's actions.
/// Settings is where Back is, Home stays, and Flip is where + is.
final class HistoryMenuUITests: VoiceMuxUITestCase {
    private let windows =
        #"[{"id":0,"index":0,"name":"editor","panes":[0,1]},{"id":1,"index":1,"name":"logs","panes":[2]},"#
        + #"{"id":2,"index":2,"name":"build","panes":[3]}]"#
    /// Newest first: the window on screen, two more in this session, and two in other sessions, one disconnected.
    private let places =
        #"[{"index":0,"name":"editor"},{"index":1,"name":"logs"},{"index":2,"name":"build"},"#
        + #"{"session":"api","index":3,"name":"server","agents":["1","2"]},"#
        + #"{"session":"ops","index":0,"name":"deploy","stale":true}]"#

    private var menu: XCUIElement { app.descendants(matching: .any)["terminal.navigation.menu"] }

    private func shoot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func openHistory() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = windows
        app.launchEnvironment["VOICEMUX_UI_TEST_HISTORY"] = places
        launchSeededSimulatorTerminal()
        let title = app.buttons["terminal.navigation.title"]
        XCTAssertTrue(title.waitToExist(timeout: 10))
        let onEditor = NSPredicate { _, _ in title.label.hasSuffix("editor") }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: onEditor, object: nil)], timeout: 5),
                       .completed, "not on editor: \(title.label)")
        tapHistoryButton()
    }

    /// Opens History and waits for `listed`, a row that should be there: not the window on screen.
    private func tapHistoryButton(listing listed: String = "logs") {
        app.buttons["terminal.navigation"].tap()
        XCTAssertTrue(menu.waitToExist(timeout: 3), "the button didn't open the menu")
        XCTAssertTrue(row(listed).waitToExist(timeout: 3), "History has no \(listed)")
    }

    private func row(_ name: String) -> XCUIElement { app.buttons["terminal.navigation.history.\(name)"] }

    func testTheButtonOpensHistoryNewestFirstWithoutTheWindowOnScreen() {
        openHistory()
        XCTAssertTrue(app.staticTexts["History"].exists || app.staticTexts["HISTORY"].exists, "no History title")
        XCTAssertTrue(app.buttons["terminal.navigation.settings"].exists, "no Settings where Back was")
        XCTAssertFalse(app.buttons["terminal.navigation.back"].exists, "History has a Back")
        XCTAssertTrue(app.buttons["terminal.navigation.home"].exists, "no Home")
        XCTAssertTrue(app.buttons["terminal.navigation.flip"].exists, "no Flip")
        XCTAssertFalse(row("editor").exists, "the window on screen is listed")
        let names = ["logs", "build", "server", "deploy"]
        for name in names { XCTAssertTrue(row(name).exists, "no \(name)") }
        let tops = names.map { row($0).frame.minY }
        XCTAssertEqual(tops, tops.sorted(), "not newest first: \(zip(names, tops).map { "\($0) \($1)" })")
        XCTAssertGreaterThan(app.buttons["terminal.navigation.flip"].frame.minY, tops.last ?? 0, "Flip isn't last")
        let server = NSPredicate(format: "label BEGINSWITH %@", "3: server, api, 1 agent needs attention, 1 working")
        let read = XCTNSPredicateExpectation(predicate: server, object: row("server"))
        XCTAssertEqual(XCTWaiter().wait(for: [read], timeout: 2), .completed, "server reads \(row("server").label)")
        shoot("history-1-open")
    }

    func testEditOpensTheWindowsActionsInPlace() {
        openHistory()
        let logs = row("logs")
        XCTAssertFalse(app.buttons["terminal.navigation.history.logs.edit"].exists, "Edit shows before a swipe")
        logs.swipeLeft()
        let edit = app.buttons["terminal.navigation.history.logs.edit"]
        XCTAssertTrue(edit.waitToExist(timeout: 2), "no Edit after a swipe left")
        shoot("history-2-swiped")
        edit.tap()
        let header = app.descendants(matching: .any)["terminal.navigation.menu.header"]
        XCTAssertTrue(header.waitToExist(timeout: 2), "Edit didn't open a grid")
        XCTAssertEqual(header.label, "1: logs")
        shoot("history-3-edit-grid")
        let title = app.buttons["terminal.navigation.title"]
        XCTAssertTrue(title.label.hasSuffix("editor"), "Edit moved off the window on screen: \(title.label)")
        // Back returns to History, where Edit came from.
        app.buttons["terminal.navigation.back"].tap()
        XCTAssertTrue(app.buttons["terminal.navigation.flip"].waitToExist(timeout: 2), "Back didn't return to History")
        XCTAssertTrue(row("logs").exists, "History lost logs")
    }

    func testTheRowItsArrowAndItsChevronEachGoToTheWindow() {
        openHistory()
        let title = app.buttons["terminal.navigation.title"]
        func assertOn(_ name: String, _ how: String) {
            XCTAssertTrue(menu.waitForNonExistence(timeout: 3), "\(how) left the menu open")
            let moved = NSPredicate { _, _ in title.label.hasSuffix(name) }
            XCTAssertEqual(
                XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: moved, object: nil)], timeout: 5),
                .completed, "\(how) didn't go to \(name): \(title.label)"
            )
        }
        row("logs").tap()
        assertOn("logs", "the row")
        tapHistoryButton(listing: "build")
        app.buttons["terminal.navigation.history.build.connect"].tap()
        assertOn("build", "the arrow")
        tapHistoryButton(listing: "editor")
        // The chevron, at the row's trailing end.
        let editor = row("editor")
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5)).tap()
        assertOn("editor", "the chevron")
    }

    func testFlipClosesTheMenu() {
        openHistory()
        app.buttons["terminal.navigation.flip"].tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 3), "Flip left the menu open")
    }
}
