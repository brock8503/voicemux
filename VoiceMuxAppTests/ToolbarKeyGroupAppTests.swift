import UIKit
import XCTest
@testable import VoiceMux

/// Measure the keys' glass in the actual terminal scene. The turned keyboard journey stays in XCUI.
@MainActor
final class ToolbarKeyGroupAppTests: XCTestCase {
    func testToolbarKeyGroupHugsItsKeysAtTheLeadingEdge() throws {
        var environment = AppHarness.seededServerEnvironment
        environment["VOICEMUX_UI_TEST_TMUX_OPTIONS"] = "{}"
        environment["VOICEMUX_UI_TEST_INPUT_READY"] = "1"
        AppHarness.launch(environment)
        defer {
            XCTAssertTrue(AppHarness.rotate(to: .portrait), "the terminal didn't return to portrait")
            AppHarness.tearDown()
        }
        XCTAssertTrue(TouchDriver.tap("library.session.resume", timeout: 15), "no Resume row")
        _ = try XCTUnwrap(Sched2.button("terminal.toolbar-key.0", timeout: 15))
        guard inputReady() else { return }
        try measure(.portrait, device: .portrait)
        // A device turned to the left displays an interface turned to the right.
        try measure(.landscapeRight, device: .landscapeLeft)
    }

    private func measure(_ orientation: UIInterfaceOrientation, device: UIDeviceOrientation) throws {
        guard AppHarness.rotate(to: orientation) else { return }
        let name = String(device.rawValue)
        XCTAssertTrue(AppHarness.spin(timeout: 5) { self.group() != nil }, "\(name): no toolbar group")
        AppHarness.spin(timeout: 1)
        defer { AppHarness.attachScreenshot("toolbar-key-group-\(name)", to: self) }
        let keys = AXDriver.findAll { $0.hasPrefix("terminal.toolbar-key.") }.filter { Sched2.isButton($0) }
        guard keys.count == 5 else { return XCTFail("\(name): expected five default keys, got \(keys.count)") }
        // A middle key's touch area includes half of each gap. Keep accessibility order, not sorted IDs.
        let middle = keys[1].accessibilityFrame
        XCTAssertFalse(middle.isEmpty)
        let compact = middle.width < 43.5
        let width: CGFloat = compact ? 40 : 44
        let spacing: CGFloat = compact ? 1 : 2
        let padding: CGFloat = compact ? 3 : 5
        let expected = width * 5 + spacing * 4 + padding * 2
        let glass = try XCTUnwrap(group()).accessibilityFrame
        XCTAssertEqual(glass.width, expected, accuracy: 1, "\(name): the keys' glass doesn't hug them")
        let window = try XCTUnwrap(AppHarness.root)
        let screen = window.convert(window.bounds, to: nil as UIWindow?)
        XCTAssertGreaterThanOrEqual(glass.minX, screen.minX, "\(name): the keys run off the screen")
        XCTAssertLessThan(glass.minX, screen.midX - expected / 2 - 40, "\(name): the keys aren't at the leading edge")
    }

    private func group() -> NSObject? {
        let controls: UIAccessibilityTraits = [.button, .staticText, .link, .image, .adjustable, .searchField]
        return AXDriver.findAll { $0 == "terminal.toolbar-key-group" }.first {
            $0.accessibilityTraits.isDisjoint(with: controls) && !($0 is UIControl) && !($0 is UITextInput)
        }
    }

    private func inputReady() -> Bool {
        let start = Date()
        let limit = start.addingTimeInterval(10)
        while Date() < limit {
            if AXDriver.find("terminal.input.ready") != nil { return true }
            if Sched2.hasTrait("terminal.status.failed", .staticText) {
                XCTFail("The terminal failed before input became ready")
                return false
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        captureTimeout(start)
        XCTFail("Terminal input wasn't ready in 10 seconds")
        return false
    }

    // A late marker is evidence, never a successful launch. Keep only timing and event numbers and names.
    private func captureTimeout(_ start: Date) {
        let status = Sched2.hasTrait("terminal.status.ready", .staticText)
        var late = "never"
        let end = Date().addingTimeInterval(30)
        while Date() < end {
            if AXDriver.find("terminal.input.ready") != nil {
                late = String(Date().timeIntervalSince(start))
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        AppHarness.attachScreenshot("input-not-ready", to: self)
        let timeline = RedrawAppProbe.keptEvents().map { "\($0.number) \($0.name)" }
        let details = ["statusReady=\(status) late=\(late)"] + timeline
        let evidence = XCTAttachment(string: details.joined(separator: "\n"))
        evidence.name = "input-not-ready-log-events"
        evidence.lifetime = .keepAlways
        add(evidence)
    }
}
