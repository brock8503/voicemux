import UIKit
import XCTest
@testable import VoiceMux

@MainActor
final class AgentVoiceSheetAppTests: XCTestCase {
    func testCarryingAConversationIntoVoiceOpensAtFullHeight() {
        launchTerminal(script: "voice-captions")
        tapButton("agent.dock")
        XCTAssertTrue(AXDriver.waitForAbsence("agent.dock.placeholder", timeout: 3), "the conversation never started")
        tapButton("agent.dock.voice")
        guard let window = AppHarness.root, waitForContainer("agent.voice", timeout: 4) != nil else {
            return XCTFail("the orb opened no voice screen")
        }
        let limit = window.bounds.height * 0.25
        var lastFrame = CGRect.null
        let fullHeight = AppHarness.spin(timeout: 3) {
            guard let screen = self.container("agent.voice") else { return false }
            lastFrame = screen.accessibilityFrame
            return !lastFrame.isEmpty && lastFrame.isFiniteFrame && lastFrame.intersects(window.bounds)
                && lastFrame.minY < limit
        }
        XCTAssertTrue(fullHeight, "voice screen \(lastFrame) did not open above y=\(limit)")
    }

    func testSwipingDownOnHomeReturnsToTheAskBar() {
        launchTerminal(script: "voice-go-home")
        tapButton("agent.dock.voice")
        XCTAssertNotNil(waitForContainer("agent.voice", timeout: 3))
        XCTAssertTrue(AppHarness.spin(timeout: 4) {
            AXDriver.findAll { $0 == "agent.voice.caption" }.contains {
                $0.accessibilityTraits.contains(.staticText) && $0.accessibilityLabel?.contains("home screen") == true
            }
        }, "no Home caption")

        dragSheet("agent.voice", to: 0.6)
        guard AXDriver.waitFor("agent.drawer", timeout: 4) != nil else {
            return XCTFail("swiping voice down showed no drawer")
        }
        dragSheet("agent.drawer", to: 0.98)
        XCTAssertTrue(AXDriver.waitForAbsence("agent.drawer", timeout: 4))
        XCTAssertTrue(AXDriver.waitForAbsence("agent.voice", timeout: 3))
        guard let bar = waitForContainer("agent.ask-bar", timeout: 3) else { return XCTFail("no Ask bar") }
        XCTAssertTrue(AXDriver.isHittable(bar), "Home isn't on screen")
        XCTAssertFalse(hasHittableButton("terminal.toolbar-key.0"), "the terminal opened")
        XCTAssertFalse(hasHittableButton("agent.dock"), "the dock shows on Home")
        XCTAssertNil(AXDriver.find("agent.drawer"))
        XCTAssertNotNil(AXDriver.waitFor("agent.debug.transport", timeout: 5))
        let calls = AgentAppLaunch.probe("agent.debug.transport")
        XCTAssertTrue(calls.contains("start(voice)"), "no live voice transport")
        XCTAssertFalse(calls.contains("end"), "leaving the voice screen ended the conversation")
    }

    private func launchTerminal(script: String) {
        // Only restore a stored preference, not a fallback from the registration domain.
        let key = AgentCheckInSettingsRow.isEnabledKey
        let previous = Bundle.main.bundleIdentifier.flatMap {
            UserDefaults.standard.persistentDomain(forName: $0)?[key] as? Bool
        }
        addTeardownBlock { @MainActor in
            AgentAppLaunch.tearDown()
            if let previous { UserDefaults.standard.set(previous, forKey: key) }
        }
        AgentAppLaunch.launch(
            script: script, opensTerminal: false, environment: ["VOICEMUX_UI_TEST_INPUT_READY": "1"]
        )
        XCTAssertTrue(TouchDriver.tap("library.session.resume", timeout: 15), "no Resume row")
        Sched2.button("terminal.toolbar-key.0", timeout: 15)
        let started = Date()
        let deadline = started.addingTimeInterval(10)
        while Date() < deadline {
            if AXDriver.find("terminal.input.ready") != nil { return }
            let statuses = AXDriver.findAll { $0 == "terminal.status.failed" }
            if statuses.contains(where: { $0.accessibilityTraits.contains(.staticText) }) {
                return XCTFail("the terminal failed before input became ready")
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        recordInputTimeout(started: started)
        XCTFail("terminal input was not ready within 10 seconds")
    }

    // As in VoiceMuxUITestCase, a late signal is diagnostic only. Keep event names, never probe fields.
    private func recordInputTimeout(started: Date) {
        let statusReady = AXDriver.findAll { $0 == "terminal.status.ready" }.contains {
            $0.accessibilityTraits.contains(.staticText)
        }
        let deadline = Date().addingTimeInterval(30)
        var late: TimeInterval?
        while Date() < deadline {
            if AXDriver.find("terminal.input.ready") != nil {
                late = Date().timeIntervalSince(started)
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        AppHarness.attachScreenshot("input-not-ready", to: self)
        let events = RedrawAppProbe.keptEvents().map { "\($0.number) \($0.name)" }.joined(separator: "\n")
        let log = XCTAttachment(string: "statusReady=\(statusReady) late=\(String(describing: late))\n\(events)")
        log.name = "input-not-ready-log-events"
        log.lifetime = .keepAlways
        add(log)
    }

    private func tapButton(_ key: String) {
        guard let button = AXDriver.waitForSettled(key, timeout: 5), Sched2.isButton(button) else {
            return XCTFail("no button \(key)")
        }
        let frame = button.accessibilityFrame
        TouchDriver.tap(at: CGPoint(x: frame.midX, y: frame.midY))
    }

    // SwiftUI exposes these otherElements as containers, not their nested buttons or caption text.
    private func container(_ key: String) -> NSObject? {
        AXDriver.findAll { $0 == key }.first {
            $0.accessibilityTraits.isDisjoint(with: [.button, .staticText, .image, .link, .adjustable])
                && !($0 is UITextInput)
        }
    }

    private func waitForContainer(_ key: String, timeout: TimeInterval) -> NSObject? {
        var match: NSObject?
        AppHarness.spin(timeout: timeout) {
            match = self.container(key)
            return match != nil
        }
        return match
    }

    private func hasHittableButton(_ key: String) -> Bool {
        AXDriver.findAll { $0 == key }.contains { Sched2.isButton($0) && AXDriver.isHittable($0) }
    }

    private func dragSheet(_ key: String, to fraction: CGFloat) {
        AppHarness.waitForTransitions()
        guard let sheet = AXDriver.waitForSettled(key, timeout: 3), let window = AppHarness.root else {
            return XCTFail("no sheet \(key)")
        }
        let frame = sheet.accessibilityFrame
        TouchDriver.drag(
            from: CGPoint(x: frame.midX, y: frame.minY + 6),
            to: CGPoint(x: window.bounds.midX, y: window.bounds.height * fraction),
            hold: 0.1, steps: 12, stepDelay: 0.01
        )
    }
}

private extension CGRect {
    var isFiniteFrame: Bool { minX.isFinite && minY.isFinite && maxX.isFinite && maxY.isFinite }
}
