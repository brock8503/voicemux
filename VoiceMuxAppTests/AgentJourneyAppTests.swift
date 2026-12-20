import UIKit
import XCTest
@testable import VoiceMux

/// Two of the agent's journeys end to end in process (were AgentE2ETests' J6 and J10): voice mode's captions and
/// an approval from its chip, and each action outlined, or named in the chip, while it runs.
@MainActor
final class AgentJourneyAppTests: XCTestCase {
    private static let windows =
        #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":3,"name":"logs","panes":[4]}]"#
    private let navigation: TimeInterval = 8
    private let inDrawer: TimeInterval = 5

    override func tearDown() async throws {
        await MainActor.run { AgentAppLaunch.tearDown() }
    }

    func testJ6VoiceModeCaptionsAndApprovalTap() {
        var options = AgentAppLaunch.Options()
        options.controlReplies = [
            "runCommand": ["pane": "%0", "text": "[api] listening on :8080", "truncated": false]
        ]
        AgentAppLaunch.launch(script: "voice-approval", recordControl: true, options: options)
        XCTAssertTrue(AXDriver.tap("agent.dock.voice"), "no voice button")
        XCTAssertNotNil(AXDriver.waitFor("agent.voice", timeout: navigation), "no voice screen")
        XCTAssertTrue(
            AgentAppLaunch.waitForProbe("agent.debug.transport", containing: "start(voice)", timeout: inDrawer),
            "transport: \(AgentAppLaunch.probe("agent.debug.transport"))"
        )

        XCTAssertTrue(waitForLabel("agent.voice.caption", containing: "I need your OK"), label("agent.voice.caption"))
        XCTAssertTrue(waitForLabel("agent.voice.tool.t1", containing: "run_command, needs approval"))
        XCTAssertFalse(calls().contains { $0.hasPrefix("runCommand") }, "ran before approval")

        XCTAssertTrue(AXDriver.tap("agent.voice.tool.t1"))
        XCTAssertTrue(AXDriver.waitForAbsence("agent.voice", timeout: navigation), "voice stayed up")
        XCTAssertNotNil(AXDriver.waitFor("agent.drawer", timeout: navigation), "the chip didn't open the drawer")
        // The drawer's spring ends too slowly for waitForSettled: a touch while it still slides docks it.
        XCTAssertTrue(waitForStillFrame("agent.approval.t1.run"), "the drawer didn't open at the card")
        XCTAssertFalse(calls().contains { $0.hasPrefix("runCommand") }, "ran before the tap")

        XCTAssertTrue(TouchDriver.tap("agent.approval.t1.run"))
        let ran = AppHarness.spin(timeout: inDrawer) {
            self.calls().contains { $0.hasPrefix("runCommand(make serve ENV=staging") }
        }
        XCTAssertTrue(ran, "calls: \(calls())")
    }

    /// Reading, typing in and opening a window, then reading a pane in a window not on screen: each held 12 s so
    /// each outline is seen while its call runs.
    func testJ10ActionsAreHighlightedWhileTheyRun() {
        let hold: TimeInterval = 12
        var options = AgentAppLaunch.Options()
        options.highlightLingerMs = 5000
        options.autoSend = "walk me through it all"
        options.controlReplies = [
            "readPane": ["pane": "%0", "text": "GET /health 200", "truncated": false],
            "typeText": [String: Any]()
        ]
        options.controlReplyDelayMs = Int(hold * 1000)
        options.typeFreely = true
        options.tmuxWindows = Self.windows
        AgentAppLaunch.launch(script: "activity-highlight", recordControl: true, options: options)
        AgentAppLaunch.startDocked()

        // Reading the focused pane, before the answer.
        guard AXDriver.waitFor("agent.highlight.pane.%0", timeout: navigation) != nil else {
            return XCTFail("calls: \(calls())")
        }
        XCTAssertEqual(value("agent.highlight.pane.%0"), "reading")
        XCTAssertFalse(label("agent.dock.line").contains("Your shell is at a prompt."), "the answer came first")
        XCTAssertTrue(waitForCall { $0.hasPrefix("readPane(%0,") }, "calls: \(calls())")

        // Typing in it.
        XCTAssertNotNil(AXDriver.waitFor("agent.typing-indicator", timeout: hold + navigation), "calls: \(calls())")
        let typing = AppHarness.spin(timeout: inDrawer) { self.value("agent.highlight.pane.%0") == "typing" }
        XCTAssertTrue(typing, "outline: \(value("agent.highlight.pane.%0"))")
        XCTAssertTrue(waitForCall { $0.hasPrefix("typeText(make test") && $0.hasSuffix("pane: %0)") }, "\(calls())")

        // The new window's tab: index 1, the first free number after 0 (tmux fills the gap before 3).
        XCTAssertNotNil(AXDriver.waitFor("agent.highlight.window.1", timeout: hold + navigation), "calls: \(calls())")
        XCTAssertEqual(value("agent.highlight.window.1"), "new window")
        XCTAssertTrue(waitForCall { $0 == "newWindow(name: tests)" }, "calls: \(calls())")

        // A pane in a window not on screen is named in the chip, not outlined.
        XCTAssertTrue(
            waitForLabel("agent.activity-chip", containing: "Agent is reading pane %4 in 3:logs", timeout: navigation),
            label("agent.activity-chip")
        )
        XCTAssertNil(AXDriver.find("agent.highlight.pane.%4"), "a pane not on screen is outlined")
        // A held call is recorded as it starts, a moment after the chip names it.
        for pane in ["%0", "%4"] {
            let acted = AppHarness.spin(timeout: inDrawer) {
                self.calls().contains { $0.contains("(\(pane),") || $0.hasSuffix("pane: \(pane))") }
            }
            XCTAssertTrue(acted, "no call on \(pane): \(calls())")
        }

        XCTAssertTrue(
            waitForLabel("agent.dock.line", containing: "The logs are quiet.", timeout: hold + navigation),
            label("agent.dock.line")
        )
        XCTAssertTrue(swipeUpToTranscript(containing: "The logs are quiet."), "the transcript lacks the answer")
    }

    /// Swipes the dock up into the drawer and says whether its transcript shows `text`. Up by a swipe: a tap could
    /// land on the chip in the dock, which jumps to the logs window instead.
    private func swipeUpToTranscript(containing text: String) -> Bool {
        guard let dock = AXDriver.find("agent.dock") else { return false }
        let bar = dock.accessibilityFrame
        TouchDriver.drag(
            from: CGPoint(x: bar.minX + 30, y: bar.midY), to: CGPoint(x: bar.minX + 30, y: bar.midY - 300), steps: 12
        )
        guard let transcript = AXDriver.waitFor("agent.transcript", timeout: navigation) else { return false }
        return AppHarness.spin(timeout: inDrawer) {
            AXDriver.labels(inside: transcript).contains { $0.contains(text) }
        }
    }

    /// Waits until `key`'s element is hittable and its frame holds over three looks 0.2 s apart.
    private func waitForStillFrame(_ key: String, timeout: TimeInterval = 5) -> Bool {
        var frames: [CGRect] = []
        return AppHarness.spin(timeout: timeout) {
            guard let element = AXDriver.find(key), AXDriver.isHittable(element) else {
                frames = []
                return false
            }
            frames = Array((frames + [element.accessibilityFrame]).suffix(3))
            if frames.count == 3, frames.allSatisfy({ $0 == frames[0] }) { return true }
            AppHarness.spin(timeout: 0.2)
            return false
        }
    }

    private func calls() -> [String] { AgentAppLaunch.probe("agent.debug.calls") }

    /// Waits for a recorded call `matches`: the probe's value follows the recorder a frame or more behind.
    private func waitForCall(_ matches: @escaping (String) -> Bool) -> Bool {
        AppHarness.spin(timeout: inDrawer) { self.calls().contains(where: matches) }
    }

    private func label(_ key: String) -> String { AXDriver.find(key)?.accessibilityLabel ?? "" }

    private func value(_ key: String) -> String { AXDriver.find(key)?.accessibilityValue ?? "" }

    private func waitForLabel(_ key: String, containing text: String, timeout: TimeInterval = 5) -> Bool {
        AppHarness.spin(timeout: timeout) { self.label(key).contains(text) }
    }
}
