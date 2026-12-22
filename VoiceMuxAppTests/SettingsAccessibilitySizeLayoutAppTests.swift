import UIKit
import XCTest
@testable import VoiceMux

/// At the largest text size, Settings' theme preview puts its theme's name under "Preview" when both don't fit on a
/// line, so no word breaks. (SettingsAccessibilitySizeLayoutUITests' preview test, moved in process.)
@MainActor
final class SettingsAccessibilitySizeLayoutAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testThePreviewPutsItsThemesNameUnderPreviewWhereBothDontFit() {
        var environment = AppHarness.seededServerEnvironment
        environment["VOICEMUX_UI_TEST_THEME"] = "voicemuxLight"
        AppHarness.launch(environment, contentSize: .accessibilityExtraExtraExtraLarge)
        Sched2.openSettingsFromHome()

        let found = AXDriver.scroll("settings.form") { self.caption() != nil }
        guard found, let (preview, name) = caption() else { return XCTFail("no visible Preview and theme name") }
        AppHarness.attachScreenshot("preview-caption-largest-text", to: self)
        let nameFrame = name.accessibilityFrame
        let previewFrame = preview.accessibilityFrame
        XCTAssertGreaterThanOrEqual(
            nameFrame.minY, previewFrame.maxY - 1,
            "the theme's name sits beside Preview, broken mid-word: \(nameFrame) beside \(previewFrame)"
        )
    }

    private func caption() -> (NSObject, NSObject)? {
        guard let form = AXDriver.find("settings.form") else { return nil }
        let texts = AXDriver.elements(inside: form).filter {
            $0.accessibilityTraits.contains(.staticText) && form.accessibilityFrame.contains($0.accessibilityFrame)
        }
        guard let preview = texts.first(where: { $0.accessibilityLabel == "Preview" }),
              let name = texts.first(where: { $0.accessibilityLabel?.hasPrefix("Catppuccin") == true }) else {
            return nil
        }
        return (preview, name)
    }
}
