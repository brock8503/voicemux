import UIKit
import XCTest
@testable import VoiceMux

/// New Shortcut's Action picker. The font and theme checks stay in ControlsChoicesUITests.
@MainActor
final class ControlsChoicesAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run {
            AppHarness.root?.endEditing(true)
            AppHarness.root?.rootViewController?.dismiss(animated: false)
            AppHarness.waitForTransitions()
            AppHarness.tearDown()
        }
    }

    func testTheShortcutActionIsASegmentedPicker() throws {
        var environment = AppHarness.seededServerEnvironment
        environment["VOICEMUX_UI_TEST_INPUT_READY"] = "1"
        AppHarness.launch(environment)
        XCTAssertTrue(TouchDriver.tap("library.session.resume", timeout: 15))
        Sched2.button("terminal.toolbar-key.0", timeout: 15)
        var failed = false
        let ready = AppHarness.spin(timeout: 10) {
            if AXDriver.find("terminal.input.ready") != nil { return true }
            failed = AXDriver.findAll { $0 == "terminal.status.failed" }.contains {
                $0.accessibilityTraits.contains(.staticText)
            }
            return failed
        }
        guard ready && !failed else { return XCTFail("terminal failed or input never got ready") }
        XCTAssertTrue(TouchDriver.longPress("terminal.toolbar-key.0", duration: 1.2))
        Sched2.button("terminal.shortcuts.tab.favorites", timeout: 3)
        XCTAssertTrue(TouchDriver.tap("terminal.shortcuts.tab.favorites"))
        Sched2.button("terminal.shortcuts.add")
        XCTAssertTrue(TouchDriver.tap("terminal.shortcuts.add"))
        XCTAssertNotNil(AXDriver.navigationBar("New Shortcut", timeout: 3), "no New Shortcut")
        AppHarness.waitForTransitions()

        var picker: UISegmentedControl?
        AppHarness.spin(timeout: 3) {
            picker = AppHarness.root.flatMap { self.firstPicker(in: $0) }
            return picker != nil
        }
        let action = try XCTUnwrap(picker, "the Action picker isn't segmented")
        XCTAssertEqual(action.numberOfSegments, 3, "unexpected segment, including one without an AX label")
        let buttons = segments(in: action)
        XCTAssertEqual(buttons.map(\.accessibilityLabel), ["Text", "Ctrl", "Key"])
        let ctrl = try XCTUnwrap(buttons.first { $0.accessibilityLabel == "Ctrl" })
        let frame = ctrl.accessibilityFrame
        TouchDriver.tap(at: CGPoint(x: frame.midX, y: frame.midY))
        XCTAssertEqual(action.selectedSegmentIndex, 1)
        let selected = segments(in: action).first { $0.accessibilityLabel == "Ctrl" }
        XCTAssertTrue(selected?.accessibilityTraits.contains(.selected) == true, "Ctrl isn't selected")
    }

    private func firstPicker(in view: UIView) -> UISegmentedControl? {
        guard !view.isHidden, view.alpha > 0 else { return nil }
        if let control = view as? UISegmentedControl { return control }
        for child in view.subviews {
            if let control = firstPicker(in: child) { return control }
        }
        return nil
    }

    /// Read the segment buttons' accessibility labels, not just the titles used to draw the control.
    private func segments(in control: UISegmentedControl) -> [NSObject] {
        AXDriver.elements(inside: control).filter { $0.accessibilityTraits.contains(.button) }
    }
}
