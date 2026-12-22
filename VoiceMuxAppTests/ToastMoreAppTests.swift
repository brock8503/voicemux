import UIKit
import XCTest
@testable import VoiceMux

/// A failed Settings save offers Try Again on a toast, not an alert. A real touch on the toast must retry the save.
@MainActor
final class ToastMoreAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testAFailedSettingsSaveIsAToastWithTryAgain() throws {
        AppHarness.launch(["VOICEMUX_UI_TEST_SETTINGS_SAVE_FAILS": "once"])
        Sched2.openSettingsFromHome()
        let key = "settings.predict-typing"
        Sched2.reachInSettings(key)
        let before = try XCTUnwrap(AppHarness.model?.terminalSettings.predictsTyping)
        XCTAssertEqual(Sched2.switchValue(key), before ? "1" : "0")
        Sched2.flipSwitch(key)

        let action = try XCTUnwrap(AXDriver.waitForSettled("toast.action", timeout: 5), "no toast")
        XCTAssertTrue(Sched2.isButton(action), "Try Again isn't a button")
        XCTAssertEqual(action.accessibilityLabel, "Try Again")
        let text = try XCTUnwrap(AXDriver.find("toast.text"))
        XCTAssertTrue(text.accessibilityTraits.contains(.staticText), "no toast text")
        XCTAssertEqual(text.accessibilityLabel, "Settings weren’t saved")
        XCTAssertNil(AXDriver.alert(timeout: 0), "an alert showed too")
        AppHarness.attachScreenshot("settings-save-failed", to: self)

        // A no-op action could dismiss the toast without saving. Check the pending change on both sides of the tap.
        XCTAssertNotNil(AppHarness.model?.unsavedTerminalSettings)
        XCTAssertTrue(TouchDriver.tap("toast.action"), "no Try Again to tap")
        XCTAssertTrue(AXDriver.waitForAbsence("toast", timeout: 3), "Try Again left the toast")
        XCTAssertNil(AXDriver.waitFor("toast", timeout: 2), "Try Again failed too")
        let saved = AppHarness.spin(timeout: 2) {
            guard let model = AppHarness.model else { return false }
            return model.unsavedTerminalSettings == nil && model.terminalSettings.predictsTyping == !before
        }
        XCTAssertTrue(saved, "Try Again didn't save the change")
    }
}
