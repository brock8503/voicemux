import UIKit
import XCTest
@testable import VoiceMux

/// The navigation button opens History: the places before this one, newest first, without the window on screen;
/// Settings where Back is, Home, and Flip last. Replaces two HistoryMenuUITests rows, each proven by mutation.
@MainActor
final class HistoryMenuAppTests: XCTestCase {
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

    private func openHistory() {
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": Self.windows,
            "VOICEMUX_UI_TEST_HISTORY": Self.places
        ])
        let onEditor = AppHarness.spin(timeout: 5) {
            AXDriver.find("terminal.navigation.title")?.accessibilityLabel?.hasSuffix("editor") == true
        }
        XCTAssertTrue(onEditor, "not on editor")
        XCTAssertTrue(AXDriver.tap("terminal.navigation"), "no navigation button")
        XCTAssertNotNil(AXDriver.waitFor("terminal.navigation.flip", timeout: 3), "the button didn't open History")
        XCTAssertNotNil(AXDriver.waitForSettled(row("logs"), timeout: 3), "History has no logs")
    }

    func testFlipClosesTheMenu() {
        openHistory()
        XCTAssertTrue(AXDriver.tap("terminal.navigation.flip"))
        let closed = AXDriver.waitForAbsence("terminal.navigation.flip", timeout: 3)
            && AXDriver.waitForAbsence("terminal.navigation.menu", timeout: 1)
        XCTAssertTrue(closed, "Flip left the menu open")
    }

    func testTheButtonOpensHistoryNewestFirstWithoutTheWindowOnScreen() {
        openHistory()
        XCTAssertTrue(AXDriver.find("History") != nil || AXDriver.find("HISTORY") != nil, "no History title")
        XCTAssertNotNil(AXDriver.find("terminal.navigation.settings"), "no Settings where Back was")
        XCTAssertNil(AXDriver.find("terminal.navigation.back"), "History has a Back")
        XCTAssertNotNil(AXDriver.find("terminal.navigation.home"), "no Home")
        guard let flip = AXDriver.find("terminal.navigation.flip") else { return XCTFail("no Flip") }
        XCTAssertNil(AXDriver.find(row("editor")), "the window on screen is listed")
        let names = ["logs", "build", "server", "deploy"]
        let tops = names.compactMap { AXDriver.find(row($0))?.accessibilityFrame.minY }
        XCTAssertEqual(tops.count, names.count, "a place is missing: \(tops)")
        XCTAssertEqual(tops, tops.sorted(), "not newest first: \(zip(names, tops).map { "\($0) \($1)" })")
        XCTAssertGreaterThan(flip.accessibilityFrame.minY, tops.last ?? 0, "Flip isn't last")
        let reads = AppHarness.spin(timeout: 2) {
            AXDriver.find(row("server"))?.accessibilityLabel?
                .hasPrefix("3: server, api, 1 agent needs attention, 1 working") == true
        }
        XCTAssertTrue(reads, "server reads \(String(describing: AXDriver.find(row("server"))?.accessibilityLabel))")
        AppHarness.attachScreenshot("history-1-open", to: self)
    }
}
