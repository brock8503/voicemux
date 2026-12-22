import UIKit
import XCTest
@testable import VoiceMux

/// The terminal's navigation menu over the simulated tmux server, through the real controller (replaces
/// seven NavigationMenuUITests rows, each proven by mutation).
@MainActor
final class NavigationMenuAppTests: XCTestCase {
    private static let longName = "a-very-long-window-name-that-runs-past-the-menu"
    private static let threeWindows =
        #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":3,"name":"logs","panes":[4]},"#
        + #"{"id":2,"index":4,"name":"a-very-long-window-name-that-runs-past-the-menu","panes":[5]}]"#

    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    /// The title's window part, found again each time: SwiftUI makes a new element as the title changes.
    private var titleLabel: String { AXDriver.find("terminal.navigation.title")?.accessibilityLabel ?? "" }

    /// A window's leading icon goes to it at once; its title only opens its panes.
    func testAWindowsIconGoesThereAndItsTitleOpensItsPanes() {
        AppHarness.launchSeededSimulatorTerminal(["VOICEMUX_UI_TEST_TMUX_WINDOWS": Self.threeWindows])
        XCTAssertNotNil(AXDriver.waitFor("terminal.navigation.title", timeout: 5), "no window part in the title")
        XCTAssertTrue(titleLabel.hasSuffix("window-0"), titleLabel)

        XCTAssertTrue(AXDriver.tap("terminal.navigation.title"))
        XCTAssertNotNil(AXDriver.waitFor("terminal.navigation.window.logs", timeout: 3), "no logs row")
        guard let long = AXDriver.waitForSettled("terminal.navigation.window.\(Self.longName)", timeout: 3),
              let menu = AXDriver.waitForSettled("terminal.navigation.menu", timeout: 3) else {
            return XCTFail("no long row or no menu")
        }
        XCTAssertLessThanOrEqual(
            long.accessibilityFrame.maxX, menu.accessibilityFrame.maxX + 1,
            "the long name pushed past the menu: \(long.accessibilityFrame) in \(menu.accessibilityFrame)"
        )
        AppHarness.attachScreenshot("menu-long-name", to: self)

        XCTAssertTrue(AXDriver.tap("terminal.navigation.window.logs"))
        XCTAssertNotNil(AXDriver.waitFor("terminal.navigation.split-right", timeout: 2), "logs' panes didn't open")
        // A switch would come back from tmux in a moment: give it that moment to show.
        let switched = AppHarness.spin(timeout: 1.5) { !self.titleLabel.hasSuffix("window-0") }
        XCTAssertFalse(switched, "opening a window's panes went to it: \(titleLabel)")
        XCTAssertTrue(AXDriver.tap("terminal.navigation.back"))

        XCTAssertTrue(AXDriver.tap("terminal.navigation.window.logs.connect", timeout: 3))
        XCTAssertTrue(AXDriver.waitForAbsence("terminal.navigation.menu", timeout: 2), "the icon left the menu open")
        let moved = AppHarness.spin(timeout: 5) { self.titleLabel.hasSuffix("logs") }
        XCTAssertTrue(moved, "the icon didn't go to logs: \(titleLabel)")
    }

    func testAnotherTitlePartSwapsTheOpenMenu() {
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_UI_TEST_TMUX_WINDOWS":
                #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":3,"name":"logs","panes":[4]}]"#
        ])
        // The pane part shows once the pane's name is known.
        XCTAssertTrue(AXDriver.tap("terminal.navigation.title.pane", timeout: 10))
        XCTAssertNotNil(AXDriver.waitFor("terminal.navigation.split-right", timeout: 2), "the panes menu didn't open")

        XCTAssertTrue(AXDriver.tap("terminal.navigation.title"))
        XCTAssertNotNil(
            AXDriver.waitFor("terminal.navigation.window.logs", timeout: 2),
            "the window segment closed the panes menu instead of opening the windows"
        )
        XCTAssertNotNil(AXDriver.find("terminal.navigation.menu"), "the menu closed")

        XCTAssertTrue(AXDriver.tap("terminal.navigation.title"))
        XCTAssertTrue(
            AXDriver.waitForAbsence("terminal.navigation.menu", timeout: 2),
            "tapping the open part again didn't close the menu"
        )
    }

    private func assertHomeAtTopRight(_ level: String, line: UInt = #line) {
        guard let home = AXDriver.waitForSettled("terminal.navigation.home", timeout: 2),
              let menu = AXDriver.waitForSettled("terminal.navigation.menu", timeout: 2) else {
            return XCTFail("no Home on the \(level)", line: line)
        }
        let homeFrame = home.accessibilityFrame, menuFrame = menu.accessibilityFrame
        XCTAssertGreaterThan(homeFrame.midX, menuFrame.maxX - 56,
                             "Home isn't at the right on the \(level): \(homeFrame) in \(menuFrame)", line: line)
        XCTAssertLessThan(homeFrame.midY, menuFrame.minY + 52,
                          "Home isn't at the top on the \(level): \(homeFrame) in \(menuFrame)", line: line)
    }

    /// Home is on every level, at the top right of the menu across from the back chevron, and goes Home.
    func testHomeIsAtTheTopRightOfEveryLevel() {
        AppHarness.launchSeededSimulatorTerminal()
        XCTAssertTrue(AXDriver.tap("terminal.navigation.title", timeout: 5))
        XCTAssertNotNil(AXDriver.waitFor("terminal.navigation.menu", timeout: 3), "the menu didn't open")

        XCTAssertNotNil(AXDriver.waitFor("terminal.navigation.new-window", timeout: 2))
        assertHomeAtTopRight("windows")
        guard let window = AXDriver.find(where: {
            $0.hasPrefix("terminal.navigation.window.") && !$0.hasSuffix(".connect")
        }) else { return XCTFail("no window rows") }
        XCTAssertTrue(window.accessibilityActivate(), "the window row didn't open its panes")
        XCTAssertNotNil(AXDriver.waitFor("terminal.navigation.split-right", timeout: 2))
        assertHomeAtTopRight("panes")
        AppHarness.attachScreenshot("home-on-panes", to: self)
        XCTAssertTrue(AXDriver.tap("terminal.navigation.back"))
        XCTAssertNotNil(AXDriver.waitFor("terminal.navigation.new-window", timeout: 2))
        XCTAssertTrue(AXDriver.tap("terminal.navigation.back"))
        XCTAssertNotNil(AXDriver.waitFor("terminal.navigation.new-session", timeout: 2))
        assertHomeAtTopRight("sessions")
        XCTAssertTrue(AXDriver.tap("terminal.navigation.back"))
        XCTAssertTrue(AXDriver.waitForAbsence("terminal.navigation.back", timeout: 2), "not on the servers")
        assertHomeAtTopRight("servers")
        AppHarness.attachScreenshot("home-on-servers", to: self)

        XCTAssertTrue(AXDriver.tap("terminal.navigation.home"))
        XCTAssertTrue(AXDriver.waitForAbsence("terminal.navigation.menu", timeout: 3))
        XCTAssertNotNil(AXDriver.waitFor("library.active-session.show", timeout: 5), "Home didn't go Home")
    }

    func testThePaneSegmentOpensTheWindowsPanes() {
        AppHarness.launchSeededSimulatorTerminal()
        XCTAssertTrue(AXDriver.tap("terminal.navigation.title.pane", timeout: 5), "no pane segment in the title")
        XCTAssertNotNil(
            AXDriver.waitFor("terminal.navigation.split-right", timeout: 2), "the pane segment didn't open the panes"
        )
    }

    /// The window's pane rows, as the UI test counts them: not their go-to arrows.
    private var paneRows: [NSObject] {
        AXDriver.findAll { $0.hasPrefix("terminal.navigation.pane.") && !$0.hasSuffix(".connect") }
    }

    private func askToClose() {
        guard let first = paneRows.first else { return XCTFail("no pane row") }
        XCTAssertTrue(first.accessibilityActivate(), "the pane row didn't open its grid")
        XCTAssertTrue(AXDriver.tap("terminal.navigation.pane-action.close", timeout: 3), "no Close Pane action")
    }

    /// Close Pane asks first: Cancel keeps the pane, Close Pane closes it on the simulated tmux server.
    /// The alert's buttons are pressed with real touches (AXDriver.tapAlertAction).
    func testClosePaneAsksBeforeClosingThePane() {
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]}]"#
        ])
        XCTAssertTrue(AXDriver.tap("terminal.navigation.title", timeout: 5))
        XCTAssertTrue(AXDriver.tap("terminal.navigation.window.window-0", timeout: 3), "no window in the menu")
        XCTAssertTrue(AppHarness.spin(timeout: 3) { !self.paneRows.isEmpty }, "no panes in the menu")
        let before = paneRows.count
        XCTAssertGreaterThan(before, 1, "the window needs two panes to close one")

        askToClose()
        guard let alert = AXDriver.alert(timeout: 3) else { return XCTFail("Close Pane didn't ask") }
        XCTAssertEqual(alert.title, "Close this pane?")
        XCTAssertEqual(alert.message, "Anything running in it stops.")
        XCTAssertTrue(AXDriver.tapAlertAction("Cancel"))
        XCTAssertTrue(AppHarness.spin(timeout: 3) { AXDriver.alert(timeout: 0) == nil }, "the alert stayed")
        XCTAssertTrue(AXDriver.tap("terminal.navigation.back"))
        XCTAssertTrue(AppHarness.spin(timeout: 2) { !self.paneRows.isEmpty }, "Back left the panes")
        XCTAssertEqual(paneRows.count, before, "Cancel closed the pane")

        askToClose()
        XCTAssertEqual(AXDriver.alert(timeout: 3)?.title, "Close this pane?", "Close Pane didn't ask the second time")
        XCTAssertTrue(AXDriver.tapAlertAction("Close Pane"))
        let closed = AppHarness.spin(timeout: 8) { self.paneRows.count == before - 1 }
        XCTAssertTrue(closed, "the pane stayed after confirming: \(paneRows.count) of \(before)")
    }

    /// Settings opened from a terminal has the agent's section, as Settings opened from Home does.
    func testSettingsFromATerminalHasTheAgentSection() {
        // As launchSeededSimulatorTerminal(attachesTmux: false): no input-ready wait.
        AppHarness.launch(AppHarness.seededServerEnvironment)
        XCTAssertTrue(AXDriver.tap("library.session.resume", timeout: 15), "the library never showed its resume row")
        XCTAssertNotNil(AXDriver.waitFor("terminal.toolbar-key.0", timeout: 15), "the terminal never opened")
        AppHarness.openSettingsFromTerminal()
        let agentID = AXDriver.scroll("settings.form", untilFinds: "agent.settings.agent-id")
        XCTAssertNotNil(agentID, "Settings from a terminal has no Agent section")
    }
}

/// Rename through the pane and session grids on the simulated server (was NavigationMenuUITests).
@MainActor
final class NavigationGridRenameAppTests: XCTestCase {
    private let saveID = "terminal.navigation.rename.save"

    override func tearDown() async throws {
        await MainActor.run {
            AppHarness.root?.endEditing(true)
            AppHarness.tearDown()
        }
    }

    func testRenamePaneFromItsGrid() {
        openWindowsMenu(panes: "0,1")
        tapButton("terminal.navigation.window.window-0")
        guard let row = firstRow("pane") else { return }
        XCTAssertTrue(TouchDriver.tap(row))
        let rename = "terminal.navigation.pane-action.rename"
        guard let button = Sched2.button(rename) else { return }
        XCTAssertTrue(AXDriver.isEnabled(button), "Rename is off for a tmux pane")
        XCTAssertTrue(TouchDriver.tap(rename))
        guard let field = clearField(in: "Rename Pane", initialName: "zsh") else { return }
        XCTAssertTrue(AppHarness.spin(timeout: 2) { self.saveEnabled == false }, "Save is on with no name")
        typeAndSave("api logs", in: field)

        let renamed = AppHarness.spin(timeout: 8) { self.header.contains("api logs") }
        XCTAssertTrue(renamed, "the header still reads \(header)")
        Sched2.button("terminal.navigation.pane-action.close", timeout: 0)
        XCTAssertTrue(Sched2.waitForTerminalFirstResponder(false), "the terminal took a keyboard it didn't have")
    }

    func testRenameSessionFromItsGrid() {
        openWindowsMenu(panes: "0")
        Sched2.button("terminal.navigation.new-window")
        tapButton("terminal.navigation.back")
        guard let row = firstRow("session") else { return }
        XCTAssertTrue(TouchDriver.swipe(row, from: 0.9, to: 0.5))
        tapButton("\(row).edit")
        tapButton("terminal.navigation.session-action.rename")
        guard let field = clearField(in: "Rename Session") else { return }
        typeAndSave("work", in: field)

        let renamed = AppHarness.spin(timeout: 8) { self.header == "work" }
        XCTAssertTrue(renamed, "the header still reads \(header)")
        Sched2.button("terminal.navigation.session-action.close", timeout: 0)
        AppHarness.attachScreenshot("session-renamed", to: self)
        guard let screen = AppHarness.root?.bounds else { return XCTFail("no window") }
        TouchDriver.tap(at: CGPoint(x: screen.width * 0.2, y: screen.height * 0.7))
        XCTAssertTrue(AXDriver.waitForAbsence("terminal.navigation.menu", timeout: 3), "the menu stayed open")
        let title = Sched2.button("terminal.navigation.title.session")
        XCTAssertEqual(title?.accessibilityLabel, "work", "the title kept the old name")
    }

    private var header: String { AXDriver.find("terminal.navigation.menu.header")?.accessibilityLabel ?? "" }

    private func openWindowsMenu(panes: String) {
        Sched2.watchKeyboard()
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": #"[{"id":0,"index":0,"name":"window-0","panes":[\#(panes)]}]"#
        ])
        Sched2.button("terminal.toolbar-key.0", timeout: 15)
        tapButton("terminal.navigation.title", timeout: 5)
    }

    private func tapButton(_ key: String, timeout: TimeInterval = 3, line: UInt = #line) {
        guard Sched2.button(key, timeout: timeout, line: line) != nil else { return }
        XCTAssertTrue(TouchDriver.tap(key), line: line)
    }

    private func firstRow(_ kind: String) -> String? {
        var row: NSObject?
        AppHarness.spin(timeout: 3) {
            row = AXDriver.findAll {
                $0.hasPrefix("terminal.navigation.\(kind).") && !$0.hasSuffix(".connect") && !$0.hasSuffix(".edit")
            }.first(where: Sched2.isButton)
            return row != nil
        }
        let selector = NSSelectorFromString("accessibilityIdentifier")
        guard let row, row.responds(to: selector),
              let key = row.perform(selector)?.takeUnretainedValue() as? String else {
            XCTFail("no \(kind) row among the menu buttons")
            return nil
        }
        return key
    }

    /// SwiftUI rebuilds the alert actions as the name changes. Read the current action behind the identified
    /// button each time: a missing button must not count as disabled.
    private var saveEnabled: Bool? {
        guard let alert = AXDriver.alert(timeout: 0), let save = AXDriver.find(where: { $0 == saveID }) else {
            return nil
        }
        return alert.actions.first { $0.title == save.accessibilityLabel }?.isEnabled
    }

    private func clearField(in title: String, initialName: String? = nil) -> UITextField? {
        guard let alert = AXDriver.alert(timeout: 3), alert.title == title,
              AppHarness.spin(timeout: 2, until: { alert.textFields?.first != nil }),
              let field = alert.textFields?.first else {
            XCTFail("no text field in the \(title) alert")
            return nil
        }
        if let initialName { XCTAssertEqual(field.text, initialName, "wrong initial pane name") }
        AppHarness.waitForTransitions()
        let frame = field.accessibilityFrame
        TouchDriver.tap(at: CGPoint(x: frame.midX, y: frame.midY))
        guard AppHarness.spin(timeout: 2, until: { field.isFirstResponder }), Sched2.waitForKeyboard() else {
            XCTFail("the alert's field didn't take the keyboard")
            return nil
        }
        // Match XCUI typeText's literal keys rather than applying the keyboard's automatic capitals or corrections.
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.inlinePredictionType = .no
        field.reloadInputViews()
        let keyboard = (NSClassFromString("UIKeyboardImpl") as AnyObject?)?
            .perform(NSSelectorFromString("activeInstance"))?.takeUnretainedValue() as? NSObject
        let delete = NSSelectorFromString("deleteFromInput")
        guard let keyboard, keyboard.responds(to: delete) else {
            XCTFail("no software keyboard delete key")
            return nil
        }
        for _ in 0..<(field.text ?? "").count {
            keyboard.perform(delete)
            AppHarness.spin(timeout: 0.05)
        }
        XCTAssertEqual(field.text, "", "the delete key didn't clear the field")
        return field
    }

    private func typeAndSave(_ name: String, in field: UITextField) {
        Sched2.typeKeys(name)
        XCTAssertEqual(field.text, name, "the keyboard changed what was typed")
        XCTAssertTrue(AppHarness.spin(timeout: 2) { self.saveEnabled == true }, "Save is off with a name")
        guard Sched2.button(saveID) != nil else { return }
        XCTAssertTrue(TouchDriver.tap(saveID))
        XCTAssertTrue(AppHarness.spin(timeout: 3) { AXDriver.alert(timeout: 0) == nil }, "the alert stayed open")
    }
}
