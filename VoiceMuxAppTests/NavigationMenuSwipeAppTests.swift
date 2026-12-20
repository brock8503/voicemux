import UIKit
import XCTest
@testable import VoiceMux

/// The navigation menu's swipes, by real drags over the simulated tmux server: a sideways swipe opens one row on
/// Edit, which opens its grid; a drag up scrolls instead. Replaces NavigationMenuUITests'
/// testSwipingAWindowShowsEditWhichOpensItsGrid, testSwipingASessionShowsEditAndItsGrid,
/// testAVerticalDragScrollsTheWindowsWithoutShowingEdit and testASwipeOpensOnlyItsRowAmongRowsOfTheSameName, each
/// proven by mutation.
@MainActor
final class NavigationMenuSwipeAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    private var titleLabel: String { AXDriver.find("terminal.navigation.title")?.accessibilityLabel ?? "" }

    /// XCUITest's swipeLeft: a quick drag right to left across `element` at its middle height.
    private func swipeLeft(_ element: NSObject) {
        let frame = element.accessibilityFrame
        TouchDriver.drag(
            from: CGPoint(x: frame.maxX - 20, y: frame.midY), to: CGPoint(x: frame.minX + 20, y: frame.midY),
            steps: 10, stepDelay: 0.01
        )
    }

    private func openWindowsMenu() {
        XCTAssertTrue(AXDriver.tap("terminal.navigation.title", timeout: 5), "no window part in the title")
        XCTAssertNotNil(AXDriver.waitForSettled("terminal.navigation.menu", timeout: 3), "the menu didn't open")
    }

    func testSwipingAWindowShowsEditWhichOpensItsGrid() {
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_UI_TEST_TMUX_WINDOWS":
                #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":3,"name":"logs","panes":[4,5]}]"#
        ])
        openWindowsMenu()
        guard let logs = AXDriver.waitForSettled("terminal.navigation.window.logs", timeout: 3) else {
            return XCTFail("no logs window in the menu")
        }
        XCTAssertNil(AXDriver.find("terminal.navigation.window.logs.edit"), "Edit shows before a swipe")
        swipeLeft(logs)
        XCTAssertNotNil(
            AXDriver.waitForSettled("terminal.navigation.window.logs.edit", timeout: 3), "a swipe left didn't show Edit"
        )
        AppHarness.attachScreenshot("window-edit", to: self)
        XCTAssertTrue(AXDriver.tap("terminal.navigation.window.logs.edit"))

        guard let header = AXDriver.waitFor("terminal.navigation.menu.header", timeout: 3) else {
            return XCTFail("Edit didn't open a grid")
        }
        XCTAssertEqual(header.accessibilityLabel, "3: logs")
        for action in ["open", "rename", "split-right", "split-down", "layout", "move", "close"] {
            XCTAssertNotNil(AXDriver.find("terminal.navigation.window-action.\(action)"), "no \(action) tile")
        }
        AppHarness.attachScreenshot("window-grid", to: self)
        XCTAssertTrue(AXDriver.tap("terminal.navigation.window-action.layout"))

        XCTAssertNotNil(AXDriver.waitFor("terminal.navigation.layout.even-horizontal", timeout: 3), "no layout grid")
        for preset in ["even-horizontal", "even-vertical", "main-horizontal", "main-vertical", "tiled"] {
            XCTAssertNotNil(AXDriver.find("terminal.navigation.layout.\(preset)"), "no \(preset) tile")
        }
        let layoutHeader = AppHarness.spin(timeout: 2) {
            AXDriver.find("terminal.navigation.menu.header")?.accessibilityLabel == "3: Layout"
        }
        let headerLabel = AXDriver.find("terminal.navigation.menu.header")?.accessibilityLabel
        XCTAssertTrue(layoutHeader, "header: \(String(describing: headerLabel))")
        AppHarness.attachScreenshot("layout-grid", to: self)
        XCTAssertTrue(AXDriver.tap("terminal.navigation.layout.even-horizontal"))
        XCTAssertTrue(AXDriver.waitForAbsence("terminal.navigation.menu", timeout: 3), "a layout didn't close the menu")
    }

    /// A swipe left on the session on screen shows Edit, which opens its grid; New Window there opens a window and
    /// closes the menu. Detach Others stays off with this the session's only client.
    func testSwipingASessionShowsEditAndItsGrid() {
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        ])
        XCTAssertNotNil(AXDriver.waitFor("terminal.navigation.title", timeout: 5))
        let titleBefore = titleLabel
        openWindowsMenu()
        XCTAssertNotNil(AXDriver.waitFor("terminal.navigation.new-window", timeout: 3))
        XCTAssertTrue(AXDriver.tap("terminal.navigation.back"))
        XCTAssertNotNil(AXDriver.waitFor("terminal.navigation.new-session", timeout: 3))

        guard let row = AXDriver.find(where: {
            $0.hasPrefix("terminal.navigation.session.") && !$0.hasSuffix(".connect") && !$0.hasSuffix(".edit")
        }) else { return XCTFail("no session rows") }
        let identifier = (row.value(forKey: "accessibilityIdentifier") as? String) ?? ""
        XCTAssertNil(AXDriver.find("\(identifier).edit"), "Edit shows before a swipe")
        guard let settled = AXDriver.waitForSettled(identifier, timeout: 3) else { return XCTFail("no \(identifier)") }
        swipeLeft(settled)
        XCTAssertNotNil(AXDriver.waitForSettled("\(identifier).edit", timeout: 3), "a swipe left didn't show Edit")
        AppHarness.attachScreenshot("session-edit", to: self)
        XCTAssertTrue(AXDriver.tap("\(identifier).edit"))

        guard let header = AXDriver.waitFor("terminal.navigation.menu.header", timeout: 3) else {
            return XCTFail("Edit didn't open a grid")
        }
        XCTAssertEqual(
            header.accessibilityLabel, String(identifier.dropFirst("terminal.navigation.session.".count)),
            "the header isn't the name"
        )
        for action in ["open", "rename", "new-window", "detach-others", "close"] {
            XCTAssertNotNil(AXDriver.find("terminal.navigation.session-action.\(action)"), "no \(action) tile")
        }
        guard let detach = AXDriver.find("terminal.navigation.session-action.detach-others"),
              let newWindow = AXDriver.find("terminal.navigation.session-action.new-window") else { return }
        XCTAssertFalse(AXDriver.isEnabled(detach), "no other client to detach")
        XCTAssertTrue(AXDriver.isEnabled(newWindow))
        AppHarness.attachScreenshot("session-grid", to: self)

        XCTAssertTrue(AXDriver.tap("terminal.navigation.session-action.new-window"))
        XCTAssertTrue(
            AXDriver.waitForAbsence("terminal.navigation.menu", timeout: 3), "New Window didn't close the menu"
        )
        let changed = AppHarness.spin(timeout: 5) { self.titleLabel != titleBefore }
        XCTAssertTrue(changed, "the title's window didn't change: \(titleLabel)")
    }

    /// A drag up a long list of windows scrolls it and never shows a row's Edit.
    func testAVerticalDragScrollsTheWindowsWithoutShowingEdit() {
        let windows = (0..<12).map { #"{"id":\#($0),"index":\#($0),"name":"window-\#($0)","panes":[\#($0)]}"# }
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": "[" + windows.joined(separator: ",") + "]"
        ])
        openWindowsMenu()
        XCTAssertNotNil(
            AXDriver.waitForSettled("terminal.navigation.window.window-1", timeout: 3), "no windows in the menu"
        )
        guard let menu = AXDriver.waitForSettled("terminal.navigation.menu", timeout: 3)?.accessibilityFrame else {
            return XCTFail("no menu")
        }
        func lastIsInView() -> Bool {
            guard let last = AXDriver.find("terminal.navigation.window.window-11")?.accessibilityFrame else {
                return false
            }
            return menu.contains(CGPoint(x: last.midX, y: last.midY))
        }
        XCTAssertFalse(lastIsInView(), "the list is short enough to show every window")
        // A drag straight up, starting on a row low in the list.
        for _ in 0..<3 where !lastIsInView() {
            TouchDriver.drag(
                from: CGPoint(x: menu.midX, y: menu.maxY - 60), to: CGPoint(x: menu.midX, y: menu.minY + 80),
                steps: 10, stepDelay: 0.01
            )
            AppHarness.spin(timeout: 2) { lastIsInView() }
        }
        XCTAssertTrue(lastIsInView(), "a drag up didn't scroll the windows")
        XCTAssertTrue(AXDriver.findAll { $0.hasSuffix(".edit") }.isEmpty, "a vertical drag showed Edit")

        // In a list that scrolls, a sideways swipe still opens a row on Edit rather than scrolling.
        guard let last = AXDriver.waitForSettled("terminal.navigation.window.window-11", timeout: 2) else {
            return XCTFail("window-11 went")
        }
        swipeLeft(last)
        XCTAssertNotNil(
            AXDriver.waitForSettled("terminal.navigation.window.window-11.edit", timeout: 3),
            "a swipe left in a scrolling list didn't show Edit"
        )
    }

    /// Windows often share a name, as tmux names them after their command: a swipe opens only the row swiped.
    func testASwipeOpensOnlyItsRowAmongRowsOfTheSameName() {
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_UI_TEST_TMUX_WINDOWS":
                #"[{"id":0,"index":0,"name":"zsh","panes":[0,1]},{"id":1,"index":1,"name":"zsh","panes":[4]}]"#
        ])
        openWindowsMenu()
        let rows = { AXDriver.findAll { $0 == "terminal.navigation.window.zsh" } }
        XCTAssertTrue(AppHarness.spin(timeout: 3) { !rows().isEmpty }, "no zsh windows in the menu")
        XCTAssertEqual(rows().count, 2)
        guard rows().count == 2 else { return }
        swipeLeft(rows()[1])
        let edits = { AXDriver.findAll { $0 == "terminal.navigation.window.zsh.edit" } }
        XCTAssertNotNil(
            AXDriver.waitForSettled("terminal.navigation.window.zsh.edit", timeout: 3), "a swipe left didn't show Edit"
        )
        XCTAssertEqual(edits().count, 1, "a swipe opened every row of the same name")
    }
}
