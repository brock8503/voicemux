import UIKit
import XCTest
@testable import VoiceMux

/// The navigation menu by touch over the simulated tmux server, through the real controller: taps beside Back,
/// outside the menu and on the chrome under it, and Settings' Done. Replaces NavigationMenuUITests'
/// testANearMissOnBackGoesBackAndNeverClosesTheMenu, testATapOnTheBottomChromeClosesTheMenuAndDoesNothingElse,
/// testTheServersLevelOpensSettingsAndAddsAServer and
/// testTheTitleAndTheButtonOpenTheMenuOnItsWindowsUntilThereIsHistory, each proven by mutation.
@MainActor
final class NavigationMenuTouchAppTests: XCTestCase {
    private let menuID = "terminal.navigation.menu"

    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    /// The menu on the windows, from the title's window part when it's closed: its frame once it holds still.
    private func openWindows(line: UInt = #line) -> CGRect? {
        if AXDriver.find(menuID) == nil {
            XCTAssertTrue(AXDriver.tap("terminal.navigation.title", timeout: 5), "no window part", line: line)
        }
        XCTAssertNotNil(
            AXDriver.waitFor("terminal.navigation.new-window", timeout: 3), "the menu isn't on the windows", line: line
        )
        guard let menu = AXDriver.waitForSettled(menuID, timeout: 3) else {
            XCTFail("the menu didn't open", line: line)
            return nil
        }
        return menu.accessibilityFrame
    }

    /// Where the UI tests tap outside the menu: a fifth in from the left, 70% down the window.
    private func tapOutside() {
        guard let screen = AppHarness.root?.bounds else { return XCTFail("no window") }
        XCTAssertNotNil(AXDriver.waitForSettled(menuID, timeout: 2), "no menu to tap outside of")
        TouchDriver.tap(at: CGPoint(x: screen.width * 0.2, y: screen.height * 0.7))
    }

    /// A tap that misses the back chevron by a little still goes back, and a tap anywhere else in the menu never
    /// closes it: only a tap outside the menu does.
    func testANearMissOnBackGoesBackAndNeverClosesTheMenu() {
        AppHarness.launchSeededSimulatorTerminal()
        XCTAssertNotNil(AXDriver.waitFor("terminal.navigation.title", timeout: 5))

        // The header's middle, on the level's name: nothing happens, and the menu stays.
        guard let header = openWindows() else { return }
        TouchDriver.tap(at: CGPoint(x: header.midX, y: header.minY + 14))
        XCTAssertFalse(AXDriver.waitForAbsence(menuID, timeout: 1), "a tap on the header closed the menu")
        XCTAssertNotNil(AXDriver.find("terminal.navigation.new-window"), "a tap on the header changed the level")

        // The chevron is drawn 18 points in from the menu's leading edge, about 26 down; beside it, at the edge:
        XCTAssertNotNil(AXDriver.find("terminal.navigation.back"))
        guard let menu = AXDriver.waitForSettled(menuID, timeout: 2)?.accessibilityFrame else {
            return XCTFail("no menu")
        }
        TouchDriver.tap(at: CGPoint(x: menu.minX + 6, y: menu.minY + 26))
        XCTAssertNotNil(
            AXDriver.waitFor("terminal.navigation.new-session", timeout: 2), "a tap left of back didn't go back"
        )
        XCTAssertNotNil(AXDriver.find(menuID), "a tap left of back closed the menu")

        // Just below and right of the chevron.
        tapOutside()
        XCTAssertTrue(AXDriver.waitForAbsence(menuID, timeout: 2), "a tap outside left the menu open")
        guard let reopened = openWindows() else { return }
        TouchDriver.tap(at: CGPoint(x: reopened.minX + 54, y: reopened.minY + 46))
        XCTAssertNotNil(
            AXDriver.waitFor("terminal.navigation.new-session", timeout: 2), "a tap below right of back didn't go back"
        )
        XCTAssertNotNil(AXDriver.find(menuID), "a tap below right of back closed the menu")
    }

    /// A tap below the open menu, on the agent's bar or the toolbar under it, closes the menu and does nothing else:
    /// the bar's empty space, a toolbar key, the composer button, and the agent's compose and orb buttons.
    func testATapOnTheBottomChromeClosesTheMenuAndDoesNothingElse() {
        AppHarness.launchSeededSimulatorTerminal()
        defer { AppHarness.root?.endEditing(true) }
        guard let toggle = AXDriver.waitFor("terminal.keyboard", timeout: 5), let screen = AppHarness.root?.bounds
        else { return XCTFail("no keyboard button") }
        if toggle.accessibilityLabel == "Show keyboard controls" { XCTAssertTrue(AXDriver.tap("terminal.keyboard")) }
        // The keyboard is another process's window: it is up once the toolbar rides above it.
        let raised = AppHarness.spin(timeout: 8) {
            (AXDriver.find("terminal.toolbar-key.0")?.accessibilityFrame.maxY ?? .infinity) < screen.height * 0.7
        }
        XCTAssertTrue(raised, "the software keyboard didn't come up")
        XCTAssertNotNil(AXDriver.waitForSettled("agent.dock.placeholder", timeout: 5), "no agent bar")

        func openPanes(line: UInt = #line) {
            XCTAssertTrue(AXDriver.tap("terminal.navigation.title.pane", timeout: 5), line: line)
            XCTAssertNotNil(AXDriver.waitForSettled(menuID, timeout: 3), "the panes menu didn't open", line: line)
        }
        func assertOnlyClosed(_ what: String, line: UInt = #line) {
            XCTAssertTrue(
                AXDriver.waitForAbsence(menuID, timeout: 2), "a tap on \(what) left the menu open", line: line
            )
            XCTAssertNil(AXDriver.find("terminal.composer.bounds"), "a tap on \(what) opened the composer", line: line)
            XCTAssertNil(AXDriver.find("agent.drawer"), "a tap on \(what) opened the agent", line: line)
            XCTAssertNil(AXDriver.find("agent.voice"), "a tap on \(what) started voice", line: line)
            XCTAssertNotEqual(
                AXDriver.find("terminal.toolbar-key.0")?.accessibilityValue, "Armed", "a tap on \(what) pressed a key",
                line: line
            )
        }
        /// A real touch: the catcher over the chrome is hidden from accessibility, so activation would press the
        /// control under it.
        func touch(_ key: String) {
            XCTAssertNotNil(AXDriver.waitForSettled(key, timeout: 3), "no \(key)")
            TouchDriver.tap(key)
        }

        // The bar's empty space, left of its buttons, at their height.
        openPanes()
        AppHarness.attachScreenshot("panes-menu-with-keyboard", to: self)
        guard let bar = AXDriver.waitForSettled("agent.dock.placeholder", timeout: 3)?.accessibilityFrame else {
            return XCTFail("no agent bar under the menu")
        }
        TouchDriver.tap(at: CGPoint(x: screen.width * 0.25, y: bar.midY))
        assertOnlyClosed("the agent bar's empty space")

        openPanes()
        touch("terminal.toolbar-key.0")
        assertOnlyClosed("a toolbar key")

        openPanes()
        touch("terminal.composer.toggle")
        assertOnlyClosed("the composer button")

        openPanes()
        touch("agent.dock")
        assertOnlyClosed("the agent's compose button")

        openPanes()
        touch("agent.dock.voice")
        assertOnlyClosed("the agent's orb")
    }

    func testTheServersLevelOpensSettingsAndAddsAServer() {
        AppHarness.launchSeededSimulatorTerminal()
        func openServers() {
            XCTAssertTrue(AXDriver.tap("terminal.navigation.title", timeout: 5), "no window part in the title")
            XCTAssertNotNil(AXDriver.waitFor(menuID, timeout: 3), "the menu didn't open")
            for _ in 0..<6 where AXDriver.waitFor("terminal.navigation.back", timeout: 1) != nil {
                AXDriver.tap("terminal.navigation.back")
            }
        }

        openServers()
        guard let settings = AXDriver.waitForSettled("terminal.navigation.settings", timeout: 2),
              let menu = AXDriver.waitForSettled(menuID, timeout: 2) else {
            return XCTFail("no Settings on the servers")
        }
        let menuFrame = menu.accessibilityFrame, settingsFrame = settings.accessibilityFrame
        let frames = "\(settingsFrame) in \(menuFrame)"
        XCTAssertLessThan(settingsFrame.midX, menuFrame.minX + 56, "Settings isn't at the left: \(frames)")
        XCTAssertLessThan(settingsFrame.midY, menuFrame.minY + 52, "Settings isn't at the top: \(frames)")
        guard let addServer = AXDriver.find("terminal.navigation.add-server") else {
            return XCTFail("no + on the servers")
        }
        guard let server = AXDriver.find(where: { $0.hasPrefix("terminal.navigation.server.") }) else {
            return XCTFail("no server on the servers")
        }
        XCTAssertGreaterThan(
            addServer.accessibilityFrame.minY, server.accessibilityFrame.minY, "the + isn't after the servers"
        )
        AppHarness.attachScreenshot("servers-settings-add", to: self)

        XCTAssertTrue(AXDriver.tap("terminal.navigation.settings"))
        XCTAssertTrue(AXDriver.waitForAbsence(menuID, timeout: 3), "Settings left the menu up")
        XCTAssertNotNil(AXDriver.waitFor("settings.form", timeout: 5), "Settings didn't open")
        AppHarness.attachScreenshot("settings-over-terminal", to: self)
        XCTAssertNotNil(
            AXDriver.waitForSettled("terminal.settings.done", timeout: 3), "Settings over the terminal has no Done"
        )
        // Done is a toolbar item, which accessibility's activation doesn't press: a real touch.
        XCTAssertTrue(TouchDriver.tap("terminal.settings.done"))
        let closed = AXDriver.waitForAbsence("settings.theme", timeout: 3)
            && AXDriver.waitForAbsence("settings.form", timeout: 1)
        XCTAssertTrue(closed, "Done left Settings up")

        openServers()
        XCTAssertTrue(AXDriver.tap("terminal.navigation.add-server", timeout: 2))
        XCTAssertTrue(AXDriver.waitForAbsence(menuID, timeout: 3), "Add Server left the menu up")
        XCTAssertNotNil(AXDriver.waitFor("connection.host", timeout: 5), "Add Server didn't open")
        AppHarness.attachScreenshot("add-server-over-terminal", to: self)
    }

    /// With no places yet, as before tmux keeps history, the button opens the windows like the title.
    func testTheTitleAndTheButtonOpenTheMenuOnItsWindowsUntilThereIsHistory() {
        AppHarness.launchSeededSimulatorTerminal()
        guard let button = AXDriver.waitFor("terminal.navigation", timeout: 5),
              let title = AXDriver.find("terminal.navigation.title"),
              let width = AppHarness.root?.bounds.width else { return XCTFail("no title or button") }
        let titleFrame = title.accessibilityFrame, buttonFrame = button.accessibilityFrame
        XCTAssertLessThan(titleFrame.minX, width / 4, "the title isn't on the leading edge: \(titleFrame)")
        XCTAssertGreaterThan(buttonFrame.midX, width * 3 / 4, "the button isn't under a right thumb: \(buttonFrame)")
        XCTAssertNil(AXDriver.find("terminal.home"), "Home is in the menu now")

        XCTAssertTrue(AXDriver.tap("terminal.navigation.title"))
        XCTAssertNotNil(AXDriver.waitFor(menuID, timeout: 3))
        AppHarness.attachScreenshot("menu-windows", to: self)
        XCTAssertNotNil(AXDriver.waitFor("terminal.navigation.new-window", timeout: 2))
        guard let window = AXDriver.find(where: {
            $0.hasPrefix("terminal.navigation.window.") && !$0.hasSuffix(".connect") && !$0.hasSuffix(".edit")
        }) else { return XCTFail("no window rows") }

        // The title opens the window's panes (the row's own action, its tap's); back returns to the windows.
        XCTAssertTrue(window.accessibilityActivate(), "the window row didn't open")
        XCTAssertNotNil(AXDriver.waitFor("terminal.navigation.split-right", timeout: 2))
        XCTAssertNotNil(AXDriver.find("terminal.navigation.split-down"))
        XCTAssertNil(AXDriver.find("terminal.navigation.split"), "split no longer takes a tap to show its directions")
        XCTAssertTrue(AXDriver.tap("terminal.navigation.back"))
        XCTAssertNotNil(AXDriver.waitFor("terminal.navigation.new-window", timeout: 2))
        XCTAssertTrue(AXDriver.tap("terminal.navigation.back"))
        XCTAssertNotNil(AXDriver.waitFor("terminal.navigation.new-session", timeout: 2))
        XCTAssertTrue(AXDriver.tap("terminal.navigation.back"))
        XCTAssertNotNil(AXDriver.waitFor("terminal.navigation.home", timeout: 2))
        XCTAssertNil(AXDriver.find("terminal.navigation.back"))

        // A tap outside closes it.
        tapOutside()
        XCTAssertTrue(AXDriver.waitForAbsence(menuID, timeout: 2), "a tap outside left the menu open")

        // With no places, the button opens the windows too, not an empty History.
        XCTAssertTrue(AXDriver.tap("terminal.navigation"))
        XCTAssertNotNil(AXDriver.waitFor(menuID, timeout: 3))
        XCTAssertNotNil(AXDriver.waitFor("terminal.navigation.new-window", timeout: 2), "it opened History")
        XCTAssertNil(AXDriver.find("terminal.navigation.flip"))
        tapOutside()
        XCTAssertTrue(AXDriver.waitForAbsence(menuID, timeout: 2), "the second tap outside left the menu open")

        // The session half opens the server's sessions.
        guard let session = AXDriver.find("terminal.navigation.title.session"),
              let windowPart = AXDriver.find("terminal.navigation.title") else { return XCTFail("no session half") }
        XCTAssertLessThan(session.accessibilityFrame.maxX, windowPart.accessibilityFrame.minX + 1,
                          "the session half isn't before the window half")
        XCTAssertTrue(AXDriver.tap("terminal.navigation.title.session"))
        XCTAssertNotNil(AXDriver.waitFor(menuID, timeout: 3))
        XCTAssertNotNil(AXDriver.waitFor("terminal.navigation.new-session", timeout: 2))
        XCTAssertNil(AXDriver.find("terminal.navigation.new-window"))
        AppHarness.attachScreenshot("title-session-opens-sessions", to: self)
    }
}
