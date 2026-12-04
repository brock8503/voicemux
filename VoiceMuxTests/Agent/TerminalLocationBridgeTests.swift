import XCTest

@testable import VoiceMux

@MainActor
final class TerminalLocationBridgeTests: XCTestCase {
    private let main = TerminalLocationTitle(session: "main", window: "editor", pane: "vim")
    private let logs = TerminalLocationTitle(session: "logs", window: nil, pane: nil)

    func testPublishesTheShownScreensLocation() {
        let bridge = TerminalLocationBridge()
        XCTAssertNil(bridge.location)
        XCTAssertFalse(bridge.canOpenMenu)

        bridge.publish(owner: "a", location: main, opensPanes: true) { _ in }
        XCTAssertEqual(bridge.location, main)
        XCTAssertTrue(bridge.opensPanes)
        XCTAssertTrue(bridge.canOpenMenu)
    }

    func testClearsWhenTheScreenIsNoLongerShown() {
        let bridge = TerminalLocationBridge()
        bridge.publish(owner: "a", location: main, opensPanes: true) { _ in }
        bridge.withdraw(owner: "a")
        XCTAssertNil(bridge.location)
        XCTAssertFalse(bridge.opensPanes)
        XCTAssertFalse(bridge.canOpenMenu)
    }

    func testAnOlderScreenLeavingKeepsTheNewerOne() {
        let bridge = TerminalLocationBridge()
        bridge.publish(owner: "a", location: main, opensPanes: true) { _ in }
        bridge.publish(owner: "b", location: logs, opensPanes: false) { _ in }
        bridge.withdraw(owner: "a")
        XCTAssertEqual(bridge.location, logs)
        XCTAssertTrue(bridge.canOpenMenu)
    }

    func testOpeningTheMenuDocksTheAgentFirst() {
        let bridge = TerminalLocationBridge()
        var opened: [GhosttyLocationTitlePart] = []
        bridge.publish(owner: "a", location: main, opensPanes: true) { opened.append($0) }
        var waiting: [() -> Void] = []

        bridge.openMenu(from: .window) { waiting.append($0) }
        XCTAssertTrue(opened.isEmpty, "the menu waits for the agent to dock")
        XCTAssertEqual(waiting.count, 1)

        waiting.forEach { $0() }
        XCTAssertEqual(opened, [.window])
    }

    func testOpeningWithoutAScreenDoesNothing() {
        let bridge = TerminalLocationBridge()
        var docked = false
        bridge.openMenu(from: .window) { _ in docked = true }
        XCTAssertFalse(docked, "nothing to open, so the agent stays")
    }
}
