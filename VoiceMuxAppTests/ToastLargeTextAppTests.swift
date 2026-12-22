import UIKit
import XCTest
@testable import VoiceMux

/// Below the accessibility sizes a toast keeps its action beside its text, in one capsule. (ToastLargeTextUITests'
/// default-size test, moved in process; the largest size's stays, for its text-clipped accessibility audit.)
@MainActor
final class ToastLargeTextAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testTheActionStaysBesideTheTextAtTheDefaultSize() throws {
        // Match attachesTmux: false. Open the seeded terminal without requesting the input-ready probe.
        var environment = AppHarness.seededServerEnvironment
        environment["VOICEMUX_DEBUG_DICTATION_MIC_DENIED"] = "1"
        AppHarness.launch(environment)
        XCTAssertTrue(TouchDriver.tap("library.session.resume", timeout: 15))
        _ = try XCTUnwrap(Sched2.button("terminal.toolbar-key.0", timeout: 15))
        try tapButton("terminal.composer.toggle", timeout: 5)
        try tapButton("terminal.composer.mic", timeout: 3)

        let label = try XCTUnwrap(AXDriver.waitFor("toast.text", timeout: 3))
        XCTAssertTrue(label.accessibilityTraits.contains(.staticText), "toast.text isn't static text")
        _ = try XCTUnwrap(Sched2.button("toast.action", timeout: 1))
        XCTAssertTrue(toastSettled(), "the toast didn't settle")
        AppHarness.attachScreenshot("default", to: self)

        guard let text = AXDriver.find("toast.text")?.accessibilityFrame,
              let action = AXDriver.find("toast.action")?.accessibilityFrame else {
            return XCTFail("the toast went before it could be read")
        }
        XCTAssertGreaterThanOrEqual(action.minX, text.maxX - 1, "text \(text) action \(action)")
        XCTAssertLessThan(action.minY, text.maxY, "text \(text) action \(action)")
    }

    private func tapButton(_ key: String, timeout: TimeInterval) throws {
        _ = try XCTUnwrap(Sched2.button(key, timeout: timeout))
        XCTAssertTrue(TouchDriver.tap(key, timeout: timeout))
    }

    // waitForSettled can return its last sample on timeout. Require two equal frames 0.1 s apart.
    private func toastSettled() -> Bool {
        AppHarness.spin(timeout: 3) {
            guard let frame = AXDriver.find("toast")?.accessibilityFrame, !frame.isEmpty else { return false }
            AppHarness.spin(timeout: 0.1)
            return AXDriver.find("toast")?.accessibilityFrame == frame
        }
    }
}
