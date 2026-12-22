import UIKit
import XCTest
@testable import VoiceMux

/// The terminal's place on the screen and in its history across what moves it (was VoiceMuxAppUITests' tests of
/// the same): a zoomed pane keeps its bottom across a pane switch, the terminal reaches the screen's bottom edge
/// at every font size, and a reconnected pane logs its lost picture again. On the simulated tmux, in process.
@MainActor
final class TerminalLayoutAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    /// In a zoomed window, a pane sent to its bottom is still there after switching to the other pane and back,
    /// though each switch moves the zoom and resizes both panes.
    func testAZoomedPaneKeepsItsBottomAcrossAPaneSwitch() {
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]}]"#,
            "VOICEMUX_UI_TEST_TMUX_ZOOM_BY_DEFAULT": "1",
            "VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES": "2000"
        ])
        AXDriver.textInput("terminal.screen")?.resignFirstResponder()
        guard let terminal = AXDriver.waitFor("terminal.screen", timeout: 10)?.accessibilityFrame else {
            return XCTFail("no terminal screen")
        }
        AppHarness.spin(timeout: 3)

        // XCUITest's slow swipe down: a drag down the middle of the terminal.
        TouchDriver.drag(
            from: CGPoint(x: terminal.midX, y: terminal.minY + terminal.height * 0.3),
            to: CGPoint(x: terminal.midX, y: terminal.minY + terminal.height * 0.7), steps: 20, stepDelay: 0.02
        )
        guard AXDriver.waitForSettled("terminal.scrollToBottom", timeout: 5) != nil else {
            return XCTFail("scrolling up did not show the button")
        }
        XCTAssertTrue(TouchDriver.tap("terminal.scrollToBottom"))
        XCTAssertTrue(
            AXDriver.waitForAbsence("terminal.scrollToBottom", timeout: 2), "the pane did not go to the bottom"
        )

        goToPane(at: 1)
        AppHarness.spin(timeout: 1)
        AppHarness.attachScreenshot("other-pane", to: self)
        goToPane(at: 0)
        AppHarness.spin(timeout: 1)
        AppHarness.attachScreenshot("back", to: self)
        XCTAssertNil(AXDriver.find("terminal.scrollToBottom"), "the pane came back scrolled up from its bottom")
    }

    /// At every font size the terminal runs to the screen's bottom edge under the toolbar: the rows drawn under it
    /// start at the grid's last row, which ends short of the terminal's bottom edge by part of a row that depends
    /// on the font, and still reach the screen's edge, so no row is cut off above it. Each size is set in Settings
    /// from Home, and the session shown again, as the UI test did.
    func testTheTerminalReachesTheScreensBottomEdgeAtEveryFontSize() {
        AppHarness.launchSeededSimulatorTerminal()
        AXDriver.textInput("terminal.screen")?.resignFirstResponder()
        var size = 10
        for steps in [0, 3, 3, 3, 3, 3] {
            if steps > 0 {
                guard raiseFontSize(by: steps) else { return }
                size += steps
            }
            guard let screenBottom = AppHarness.root?.bounds.maxY else { return XCTFail("no window") }
            XCTAssertNotNil(AXDriver.waitFor("terminal.surface.bottom", timeout: 5), "no surface bottom probe")
            let onTheEdge = AppHarness.spin(timeout: 3) { Self.aRowEndsOnTheEdge(screenBottom: screenBottom) }
            let probe = AXDriver.find("terminal.surface.bottom")
            XCTAssertTrue(
                onTheEdge,
                "at font size \(size) the terminal ends at \(probe?.accessibilityFrame.maxY ?? -1), rows "
                    + "\(probe?.accessibilityValue ?? "?") pt, the screen at \(screenBottom)"
            )
        }
    }

    /// The terminal reaches the screen's bottom edge, and a row ends exactly on it (within 0.5 pt): the surface
    /// runs past it only by whole rows. The probe's value is the row height.
    fileprivate static func aRowEndsOnTheEdge(screenBottom: CGFloat) -> Bool {
        guard let probe = AXDriver.find("terminal.surface.bottom"),
              let cell = probe.accessibilityValue.flatMap(Double.init), cell > 0
        else { return false }
        let over = Double(probe.accessibilityFrame.maxY - screenBottom)
        guard over >= -0.5 else { return false }
        let remainder = over.truncatingRemainder(dividingBy: cell)
        return min(remainder, cell - remainder) <= 0.5
    }

    /// Home, Settings from its toolbar, the font size stepped up `steps` times (off the default size first), then
    /// back Home and into the session again; false when a step failed.
    private func raiseFontSize(by steps: Int) -> Bool {
        XCTAssertTrue(AXDriver.tap("terminal.navigation", timeout: 5), "no navigation button")
        XCTAssertTrue(AXDriver.tap("terminal.navigation.home", timeout: 3), "no Home button")
        guard AXDriver.waitForSettled("library.settings", timeout: 5) != nil else {
            XCTFail("Home didn't come")
            return false
        }
        XCTAssertTrue(TouchDriver.tap("library.settings"))
        XCTAssertNotNil(AXDriver.waitFor("settings.form", timeout: 5), "Settings didn't open")
        AXDriver.scroll("settings.form") { AXDriver.find("settings.font-size.stepper") != nil }
        if AXDriver.find("settings.use-default-font")?.accessibilityValue == "1" {
            AXDriver.tap("settings.use-default-font")
        }
        guard let stepper = AXDriver.waitFor("settings.font-size.stepper", timeout: 2) else {
            XCTFail("no font size stepper")
            return false
        }
        for _ in 0..<steps { stepper.accessibilityIncrement() }
        AppHarness.spin(timeout: 0.3)
        XCTAssertTrue(TouchDriver.tap("Home"), "no way back to Home")
        guard AXDriver.waitFor("library.active-session.show", timeout: 5) != nil else {
            XCTFail("no active session row on Home")
            return false
        }
        XCTAssertTrue(AXDriver.tap("library.active-session.show"))
        XCTAssertNotNil(AXDriver.waitFor("terminal.input.ready", timeout: 10), "the terminal didn't come back")
        AXDriver.textInput("terminal.screen")?.resignFirstResponder()
        return true
    }

    /// A connection lost under a pane with a picture tmux never kept: the reconnected pane logs the lost picture
    /// again, and still shows nothing over its cells.
    func testALostPictureIsLoggedAgainAfterTheConnectionDrops() {
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#,
            "VOICEMUX_UI_TEST_TMUX_REDRAW": "",
            "VOICEMUX_UI_TEST_TMUX_LOST_PICTURE": "23",
            "VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES": "40",
            "VOICEMUX_UI_TEST_TMUX_DROP_AFTER": "10"
        ])
        AXDriver.textInput("terminal.screen")?.resignFirstResponder()
        XCTAssertTrue(waitForMissingPictureLogs(atLeast: 1), "the lost picture wasn't logged before the drop")
        XCTAssertNotNil(AXDriver.waitFor("terminal.status.reconnecting", timeout: 30), "the connection never dropped")
        let before = missingPictureLogs().count
        XCTAssertTrue(
            AXDriver.waitForAbsence("terminal.status.reconnecting", timeout: 30), "the session never reconnected"
        )
        XCTAssertTrue(
            AXDriver.waitForAbsence("terminal.reconnect.kept", timeout: 30), "the last screen was kept for good"
        )
        XCTAssertTrue(
            waitForMissingPictureLogs(atLeast: before + 1), "the reconnected pane's lost picture wasn't logged again"
        )
        AppHarness.attachScreenshot("reconnected", to: self)
        XCTAssertTrue(
            AXDriver.findAll { $0 == "terminal.missingImage" }.isEmpty, "a mark was drawn over the lost picture's cells"
        )
    }

    /// The `kittyImage.notReceived` events the log events tap keeps (`terminal.log.events`' source), oldest first.
    private func missingPictureLogs() -> [RedrawAppProbe.Event] {
        RedrawAppProbe.keptEvents().filter { $0.name == "kittyImage.notReceived" }
    }

    /// Waits until at least `count` lost pictures are logged, each with only its reason, the picture's id and the
    /// pane's id.
    private func waitForMissingPictureLogs(atLeast count: Int, timeout: TimeInterval = 10) -> Bool {
        guard AppHarness.spin(timeout: timeout, until: { missingPictureLogs().count >= count }) else { return false }
        let expected = ["reason": "placeholders_without_image", "image": "23", "pane": "0"]
        for event in missingPictureLogs() {
            XCTAssertEqual(event.fields, expected, "the log line: \(event)")
        }
        return true
    }

    /// Goes to the window's pane at `index` through the navigation menu, and waits for the menu to close.
    private func goToPane(at index: Int) {
        RedrawAppProbe.goToPane(at: index)
        XCTAssertTrue(AXDriver.waitForAbsence("terminal.navigation.menu", timeout: 3), "the menu stayed open")
    }
}

/// The terminal's last row and fade under the toolbar, agent drawer and compose bar (was AgentUITests).
@MainActor
final class TerminalBottomEdgeAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AgentAppLaunch.tearDown() }
    }

    func testTheTerminalReachesTheScreensBottomEdge() {
        startDocked()
        XCTAssertNotNil(AXDriver.waitFor("terminal.surface.bottom", timeout: 5), "no surface bottom probe")
        guard let screenBottom = AppHarness.root?.bounds.maxY else { return XCTFail("no terminal window") }
        func expectEdge(_ what: String, line: UInt = #line) {
            let reaches = AppHarness.spin(timeout: 3) {
                TerminalLayoutAppTests.aRowEndsOnTheEdge(screenBottom: screenBottom)
            }
            let bottom = AXDriver.find("terminal.surface.bottom")?.accessibilityFrame.maxY ?? -1
            XCTAssertTrue(reaches, "with \(what) the terminal ends at \(bottom), screen at \(screenBottom)", line: line)
        }
        expectEdge("the toolbar")
        guard let drawer = openDrawer() else { return }
        expectEdge("the drawer")
        openComposerAfterDismissing(drawer)
        expectEdge("the compose bar")
    }

    func testBottomFadeKeepsItsHeightWhateverIsAtTheBottom() {
        startDocked()
        let probe = "terminal.bottom-fade.top"
        guard let screenBottom = AppHarness.root?.bounds.maxY,
              let top = AXDriver.waitFor(probe, timeout: 5)?.accessibilityFrame.minY else {
            return XCTFail("no bottom fade probe")
        }
        let height = screenBottom - top
        XCTAssertLessThanOrEqual(height, 50, "the bottom fade reaches past the edge band: \(height)")
        guard let drawer = openDrawer() else { return }
        let fadeTop = { AXDriver.find(probe)?.accessibilityFrame.minY ?? .infinity }
        XCTAssertEqual(screenBottom - fadeTop(), height, accuracy: 1, "the drawer moved the fade")
        openComposerAfterDismissing(drawer)
        XCTAssertEqual(screenBottom - fadeTop(), height, accuracy: 1, "the compose bar moved the fade")
    }

    private func startDocked() {
        AgentAppLaunch.launch(script: "live-on-start")
        Sched2.button("terminal.toolbar-key.0", timeout: 15)
        Sched2.button("agent.dock", timeout: 5)
        Sched2.startDocked()
    }

    private func openDrawer() -> CGRect? {
        Sched2.button("agent.dock")
        XCTAssertTrue(TouchDriver.tap("agent.dock"))
        let drawer = AXDriver.waitForSettled("agent.drawer", timeout: 3)
        XCTAssertNotNil(drawer, "no drawer")
        return drawer?.accessibilityFrame
    }

    private func openComposerAfterDismissing(_ drawer: CGRect) {
        guard let screen = AppHarness.root?.bounds else { return XCTFail("no terminal window") }
        TouchDriver.drag(
            from: CGPoint(x: drawer.midX, y: drawer.minY + 6), to: CGPoint(x: screen.midX, y: screen.height * 0.98),
            hold: 0.1, steps: 20, stepDelay: 1.0 / 60
        )
        XCTAssertTrue(AXDriver.waitForAbsence("agent.drawer", timeout: 4), "the drawer stayed open")
        let toggle = "terminal.composer.toggle"
        let hittable = AppHarness.spin(timeout: 5) { AXDriver.find(toggle).map(AXDriver.isHittable) == true }
        XCTAssertTrue(hittable, "the composer button isn't in reach")
        Sched2.button(toggle)
        XCTAssertTrue(TouchDriver.tap(toggle))
        XCTAssertNotNil(AXDriver.waitFor("terminal.composer.bounds", timeout: 3), "the compose bar didn't open")
    }
}
