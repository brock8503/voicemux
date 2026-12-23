import UIKit
import XCTest
@testable import VoiceMux

/// In the idle terminal, the agent composer and orb align with the composer and keyboard below them.
@MainActor
final class AgentToolbarWidthAppTests: XCTestCase {
    private var measurements: [String] = []

    func testTheAgentsGroupIsAsWideAsTheToolbarsButtonGroup() throws {
        KeyboardAppProbe.install()
        var environment = AppHarness.seededServerEnvironment
        environment["VOICEMUX_UI_TEST_INPUT_READY"] = "1"
        AppHarness.launch(environment)
        defer {
            XCTAssertTrue(AppHarness.rotate(to: .portrait), "failed to restore portrait")
            XCTAssertTrue(isClean("exit"), "keyboard or menu present at exit")
            attach(measurements, named: "agent-toolbar-widths")
            AppHarness.tearDown()
        }
        guard isClean("library"), AppHarness.root?.windowScene?.interfaceOrientation == .portrait else {
            return XCTFail("expected a fresh portrait launch without a keyboard or menu")
        }
        guard TouchDriver.tap("library.session.resume", timeout: 15) else { return }
        let first = "terminal.toolbar-key.0"
        guard waitForButton(first, timeout: 15), inputReady() else { return }
        let key = try XCTUnwrap(button(first))
        guard isClean("ready"), key.accessibilityValue != "Armed" else {
            return XCTFail("terminal wasn't idle on arrival")
        }
        try measure(.portrait)
        // Turning the device left gives the scene a right-facing interface.
        try measure(.landscapeRight)
    }

    private func measure(_ orientation: UIInterfaceOrientation) throws {
        let pairs = [("agent.dock", "terminal.composer.toggle"), ("agent.dock.voice", "terminal.keyboard")]
        let phase = "orientation=\(orientation.rawValue)"
        guard AppHarness.rotate(to: orientation) else { return }
        guard isClean(phase) else { return XCTFail("\(phase): keyboard or menu after turn") }
        for (upper, lower) in pairs {
            guard waitForButton(upper, timeout: 5), waitForButton(lower, timeout: 5) else { return }
        }
        AppHarness.spin(timeout: 1)
        guard isClean("settled \(phase)"), AppHarness.root?.windowScene?.interfaceOrientation == orientation,
              AXDriver.find("agent.dock.placeholder") != nil, AXDriver.find("agent.dock.collapsed") == nil,
              AXDriver.find("agent.drawer") == nil else { return XCTFail("\(phase): not an idle dock") }
        for (upper, lower) in pairs {
            let top = try XCTUnwrap(button(upper), "\(phase): missing \(upper)").accessibilityFrame
            let bottom = try XCTUnwrap(button(lower), "\(phase): missing \(lower)").accessibilityFrame
            let pair = "\(phase) \(upper) over \(lower)"
            measurements.append("\(pair) minX=\(top.minX),\(bottom.minX) width=\(top.width),\(bottom.width)")
            XCTAssertEqual(top.minX, bottom.minX, accuracy: 0.5, pair)
            XCTAssertEqual(top.width, bottom.width, accuracy: 0.5, pair)
        }
    }

    private func button(_ identifier: String) -> NSObject? {
        let buttons = AXDriver.findAll { $0 == identifier }.filter {
            $0.isAccessibilityElement && $0.accessibilityTraits.contains(.button) && !$0.accessibilityFrame.isEmpty
        }
        return buttons.count == 1 ? buttons.first : nil
    }

    private func waitForButton(_ identifier: String, timeout: TimeInterval) -> Bool {
        let found = AppHarness.spin(timeout: timeout) { self.button(identifier) != nil }
        XCTAssertTrue(found, "missing unique button \(identifier)")
        return found
    }

    // Never hide a keyboard to recover a missing dock. A carried keyboard invalidates this measurement.
    private func isClean(_ phase: String) -> Bool {
        guard let window = AppHarness.root else { return false }
        let guide = window.keyboardLayoutGuide.layoutFrame.intersection(window.bounds).height
        let raised = KeyboardAppProbe.isUp || (KeyboardDriver.frame?.height ?? 0) > 100 || guide > 100
        let menu = AXDriver.find("terminal.shortcuts.settings") != nil
        let edit = !AXDriver.findAllByLabel { ["Select", "Select All", "Paste"].contains($0) }.isEmpty
        measurements.append("\(phase) keyboard=\(raised) guide=\(guide) shortcuts=\(menu) edit=\(edit)")
        return !raised && !menu && !edit
    }

    private func inputReady() -> Bool {
        let start = CACurrentMediaTime()
        while CACurrentMediaTime() - start < 10 {
            if AXDriver.find("terminal.input.ready") != nil { return true }
            if Sched2.hasTrait("terminal.status.failed", .staticText) {
                XCTFail("terminal failed before input became ready")
                return false
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        // A late marker explains the failure, but never extends the ten-second assertion.
        let ready = Sched2.hasTrait("terminal.status.ready", .staticText)
        let deadline = CACurrentMediaTime() + 30
        var late = "never"
        while CACurrentMediaTime() < deadline {
            if AXDriver.find("terminal.input.ready") != nil {
                late = String(CACurrentMediaTime() - start)
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        AppHarness.attachScreenshot("input-not-ready", to: self)
        let events = RedrawAppProbe.keptEvents().map { "\($0.number) \($0.name)" }
        attach(["statusReady=\(ready) late=\(late)"] + events, named: "input-not-ready-log-events")
        XCTFail("terminal input wasn't ready in 10 seconds")
        return false
    }

    private func attach(_ lines: [String], named label: String) {
        let note = XCTAttachment(string: lines.joined(separator: "\n"))
        note.name = label
        note.lifetime = .keepAlways
        add(note)
    }
}
