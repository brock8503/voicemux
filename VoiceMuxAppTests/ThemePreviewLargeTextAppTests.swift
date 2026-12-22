import UIKit
import XCTest
@testable import VoiceMux

/// The theme preview grows with Dynamic Type so its five lines of code and status line still fit at AX5.
@MainActor
final class ThemePreviewLargeTextAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testAtTheLargestSizeThePreviewHasItsSampleRows() throws {
        AppHarness.launch(AppHarness.seededServerEnvironment, contentSize: .accessibilityExtraExtraExtraLarge)
        Sched2.openSettingsFromHome()

        // The preview is a spinner until its surface has drawn. Drag the form in both directions, as in XCUI.
        let preview = try XCTUnwrap(revealPreview(), "no hittable theme preview")
        AppHarness.attachScreenshot("theme-preview-ax5", to: self)
        let value = try XCTUnwrap(preview.accessibilityValue, "the preview has no grid value")
        let rows = try XCTUnwrap(
            value.split(separator: ",").last.flatMap { Int($0.split(separator: " ").first ?? "") },
            "no rows in \(value)"
        )
        XCTAssertGreaterThanOrEqual(rows, 6, "the preview holds \(value): too few rows for its sample")
    }

    private func revealPreview() -> NSObject? {
        for upward in [true, false] {
            for _ in 0..<30 {
                if let preview = AXDriver.find("Terminal preview"), AXDriver.isHittable(preview) { return preview }
                Sched2.dragSettings(upward: upward)
            }
        }
        return nil
    }
}
