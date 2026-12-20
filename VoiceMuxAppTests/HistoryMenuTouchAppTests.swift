import UIKit
import XCTest
@testable import VoiceMux

/// History's rows by touch: a swipe left opens Edit, the window's actions in place; the row, its arrow and its
/// chevron each go to the window. Replaces HistoryMenuUITests' testEditOpensTheWindowsActionsInPlace and
/// testTheRowItsArrowAndItsChevronEachGoToTheWindow, each proven by mutation.
@MainActor
final class HistoryMenuTouchAppTests: XCTestCase {
    private static let windows =
        #"[{"id":0,"index":0,"name":"editor","panes":[0,1]},{"id":1,"index":1,"name":"logs","panes":[2]},"#
        + #"{"id":2,"index":2,"name":"build","panes":[3]}]"#
    /// Newest first: the window on screen, two more in this session, and two in other sessions, one disconnected.
    private static let places =
        #"[{"index":0,"name":"editor"},{"index":1,"name":"logs"},{"index":2,"name":"build"},"#
        + #"{"session":"api","index":3,"name":"server","agents":["1","2"]},"#
        + #"{"session":"ops","index":0,"name":"deploy","stale":true}]"#

    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    private func row(_ name: String) -> String { "terminal.navigation.history.\(name)" }

    /// The title's window part, found again each time: SwiftUI makes a new element as the title changes.
    private var titleLabel: String { AXDriver.find("terminal.navigation.title")?.accessibilityLabel ?? "" }

    private func openHistory() {
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": Self.windows,
            "VOICEMUX_UI_TEST_HISTORY": Self.places
        ])
        let onEditor = AppHarness.spin(timeout: 5) { self.titleLabel.hasSuffix("editor") }
        XCTAssertTrue(onEditor, "not on editor: \(titleLabel)")
        tapHistoryButton()
    }

    /// Opens History and waits for `listed`, a row that should be there: not the window on screen.
    private func tapHistoryButton(listing listed: String = "logs") {
        XCTAssertTrue(AXDriver.tap("terminal.navigation", timeout: 5), "no navigation button")
        XCTAssertNotNil(AXDriver.waitFor("terminal.navigation.menu", timeout: 3), "the button didn't open the menu")
        XCTAssertNotNil(AXDriver.waitForSettled(row(listed), timeout: 3), "History has no \(listed)")
    }

    /// XCUITest's swipeLeft: a quick drag right to left across `element` at its middle height.
    private func swipeLeft(_ element: NSObject) {
        let frame = element.accessibilityFrame
        TouchDriver.drag(
            from: CGPoint(x: frame.maxX - 20, y: frame.midY), to: CGPoint(x: frame.minX + 20, y: frame.midY),
            steps: 10, stepDelay: 0.01
        )
    }

    func testEditOpensTheWindowsActionsInPlace() {
        openHistory()
        XCTAssertNil(AXDriver.find(row("logs.edit")), "Edit shows before a swipe")
        guard let logs = AXDriver.waitForSettled(row("logs"), timeout: 3) else { return XCTFail("no logs row") }
        // The row opens on Edit only by a sideways pan: a real drag.
        swipeLeft(logs)
        XCTAssertNotNil(AXDriver.waitForSettled(row("logs.edit"), timeout: 2), "no Edit after a swipe left")
        AppHarness.attachScreenshot("history-2-swiped", to: self)
        XCTAssertTrue(AXDriver.tap(row("logs.edit")))

        guard let header = AXDriver.waitFor("terminal.navigation.menu.header", timeout: 2) else {
            return XCTFail("Edit didn't open a grid")
        }
        XCTAssertEqual(header.accessibilityLabel, "1: logs")
        AppHarness.attachScreenshot("history-3-edit-grid", to: self)
        XCTAssertTrue(titleLabel.hasSuffix("editor"), "Edit moved off the window on screen: \(titleLabel)")
        // Back returns to History, where Edit came from.
        XCTAssertTrue(AXDriver.tap("terminal.navigation.back"))
        XCTAssertNotNil(AXDriver.waitFor("terminal.navigation.flip", timeout: 2), "Back didn't return to History")
        XCTAssertNotNil(AXDriver.find(row("logs")), "History lost logs")
    }

    func testTheRowItsArrowAndItsChevronEachGoToTheWindow() {
        openHistory()
        func assertOn(_ name: String, _ how: String, line: UInt = #line) {
            XCTAssertTrue(
                AXDriver.waitForAbsence("terminal.navigation.menu", timeout: 3), "\(how) left the menu open", line: line
            )
            let moved = AppHarness.spin(timeout: 5) { self.titleLabel.hasSuffix(name) }
            XCTAssertTrue(moved, "\(how) didn't go to \(name): \(titleLabel)", line: line)
        }
        // The row's own action, which its tap runs.
        XCTAssertTrue(AXDriver.tap(row("logs")))
        assertOn("logs", "the row")
        tapHistoryButton(listing: "build")
        XCTAssertTrue(AXDriver.tap(row("build.connect")))
        assertOn("build", "the arrow")
        tapHistoryButton(listing: "editor")
        // The chevron, at the row's trailing end: only a touch picks a point there.
        guard let editor = AXDriver.waitForSettled(row("editor"), timeout: 3) else { return XCTFail("no editor row") }
        let frame = editor.accessibilityFrame
        TouchDriver.tap(at: CGPoint(x: frame.minX + frame.width * 0.96, y: frame.midY))
        assertOn("editor", "the chevron")
    }
}
