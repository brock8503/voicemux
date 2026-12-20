import UIKit
import XCTest
@testable import VoiceMux

/// The agent's activity: tool cards in call order, and an action in a window not on screen named in a chip that
/// jumps there without resizing the terminal (was three of AgentUITests).
@MainActor
final class AgentActivityAppTests: XCTestCase {
    /// `window-0` with panes %0 and %1 side by side, on screen, and `3:logs` with pane %4 behind it.
    private static let windows =
        #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":3,"name":"logs","panes":[4]}]"#
    private static let readPaneReply: [String: Any] = [
        "readPane": ["pane": "%0", "text": "GET /health 200", "truncated": false]
    ]

    override func tearDown() async throws {
        await MainActor.run { AgentAppLaunch.tearDown() }
    }

    /// new_window then an allowlisted run_command, answered from canned replies, each get a card in call order.
    func testExpandedDrawerShowsToolCardsInOrder() {
        var options = AgentAppLaunch.Options()
        options.controlReplies = [
            "newWindow": [String: Any](),
            "runCommand": ["pane": "%0", "text": "Package.swift\nSources", "truncated": false]
        ]
        options.typeFreely = true
        options.autoSend = "rerun the failing test in a new window"
        AgentAppLaunch.launch(script: "new-window-run-command", recordControl: true, options: options)
        AgentAppLaunch.openDrawer()

        guard let first = AXDriver.waitFor("agent.tool.t1", timeout: 5) else { return XCTFail("calls: \(calls())") }
        XCTAssertTrue(waitForStatus("t1"), "t1: \(status("t1"))")
        guard let second = AXDriver.waitFor("agent.tool.t2", timeout: 3) else { return XCTFail("no second card") }
        XCTAssertTrue(waitForStatus("t2"), "t2: \(status("t2"))")
        XCTAssertLessThan(
            first.accessibilityFrame.minY, second.accessibilityFrame.minY,
            "t1 \(first.accessibilityFrame) t2 \(second.accessibilityFrame)"
        )
        let calls = calls()
        let windowCall = calls.firstIndex { $0.hasPrefix("newWindow(name: tests)") }
        let commandCall = calls.firstIndex { $0.hasPrefix("runCommand(ls") }
        XCTAssertNotNil(windowCall, "calls: \(calls)")
        XCTAssertNotNil(commandCall, "calls: \(calls)")
        if let windowCall, let commandCall { XCTAssertLessThan(windowCall, commandCall) }
    }

    /// An action in a window not on screen is named in a chip, not outlined; tapping it shows that window.
    func testOffscreenActionShowsChipAndJumps() {
        launchReadingLogs()
        guard AXDriver.waitFor("agent.activity-chip", timeout: 4) != nil else { return XCTFail("calls: \(calls())") }
        let named = AppHarness.spin(timeout: 3) { self.chipLabel().contains("Agent is reading pane %4 in 3:logs") }
        XCTAssertTrue(named, chipLabel())
        XCTAssertNil(AXDriver.find("agent.highlight.pane.%4"), "a pane not on screen is outlined")
        let viewport = terminalFrame()

        XCTAssertTrue(AXDriver.tap("agent.activity-chip"))
        XCTAssertTrue(waitForCall("focusPane(%4)"), "calls: \(calls())")
        XCTAssertNotNil(AXDriver.waitFor("agent.highlight.pane.%4", timeout: 3), "the logs window isn't shown")
        XCTAssertTrue(AXDriver.waitForAbsence("agent.activity-chip", timeout: 2))
        let title = AXDriver.find("terminal.navigation.title")?.accessibilityLabel ?? ""
        XCTAssertTrue(title.hasSuffix("logs"), title)
        XCTAssertEqual(terminalFrame(), viewport, "the chip came and went, and the terminal resized with it")
    }

    /// The chip is in the dock, and at the drawer's top while the drawer is up; the terminal keeps its size
    /// throughout, and a tap in the drawer docks it and shows where the agent acts.
    func testOffscreenChipShowsInTheDrawerWithoutResizingTheTerminal() {
        launchReadingLogs()
        XCTAssertNotNil(AXDriver.waitFor("agent.activity-chip", timeout: 4), "calls: \(calls())")
        let viewport = terminalFrame()

        // Up by a swipe, which a tap on the chip in the dock would not be.
        guard let dock = AXDriver.find("agent.dock") else { return XCTFail("no agent bar") }
        let bar = dock.accessibilityFrame
        TouchDriver.drag(
            from: CGPoint(x: bar.minX + 30, y: bar.midY), to: CGPoint(x: bar.minX + 30, y: bar.midY - 300), steps: 12
        )
        guard let drawer = AXDriver.waitFor("agent.drawer", timeout: 4) else {
            return XCTFail("the swipe opened no drawer")
        }
        let inDrawer = AppHarness.spin(timeout: 4) {
            guard let chip = AXDriver.find("agent.activity-chip") else { return false }
            return drawer.accessibilityFrame.contains(chip.accessibilityFrame)
        }
        XCTAssertTrue(inDrawer, "the chip isn't in the drawer")
        XCTAssertTrue(chipLabel().contains("Agent is reading pane %4 in 3:logs"), chipLabel())
        XCTAssertEqual(terminalFrame(), viewport, "the drawer's chip resized the terminal")

        XCTAssertTrue(AXDriver.tap("agent.activity-chip"))
        XCTAssertTrue(AXDriver.waitForAbsence("agent.drawer", timeout: 3), "the jump didn't dock the drawer")
        XCTAssertTrue(waitForCall("focusPane(%4)"), "calls: \(calls())")
        XCTAssertNotNil(AXDriver.waitFor("agent.highlight.pane.%4", timeout: 3))
        XCTAssertTrue(AXDriver.waitForAbsence("agent.activity-chip", timeout: 2))
        XCTAssertEqual(terminalFrame(), viewport, "the chip went, and the terminal resized")
    }

    private func launchReadingLogs() {
        var options = AgentAppLaunch.Options()
        // Long enough to tap the chip and see the window while the read still lingers.
        options.highlightLingerMs = 20000
        options.autoSend = "read the logs"
        options.controlReplies = Self.readPaneReply
        options.tmuxWindows = Self.windows
        AgentAppLaunch.launch(script: "activity-highlight", recordControl: true, options: options)
        AgentAppLaunch.startDocked()
    }

    private func calls() -> [String] { AgentAppLaunch.probe("agent.debug.calls") }

    private func waitForCall(_ prefix: String) -> Bool {
        AppHarness.spin(timeout: 3) { self.calls().contains { $0.hasPrefix(prefix) } }
    }

    private func status(_ id: String) -> String { AXDriver.find("agent.tool.\(id).status")?.accessibilityLabel ?? "" }

    private func waitForStatus(_ id: String) -> Bool {
        AppHarness.spin(timeout: 3) { self.status(id) == "done" }
    }

    private func chipLabel() -> String { AXDriver.find("agent.activity-chip")?.accessibilityLabel ?? "" }

    private func terminalFrame() -> CGRect { AXDriver.find("terminal.screen")?.accessibilityFrame ?? .null }
}
