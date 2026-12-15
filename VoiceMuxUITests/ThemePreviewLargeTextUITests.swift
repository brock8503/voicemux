import XCTest

/// The theme's preview in Settings grows with the text size, as the terminal's font does, so at the largest size it
/// still has the rows its sample draws (five lines of code and vim's status line), not only the status line.
final class ThemePreviewLargeTextUITests: VoiceMuxUITestCase {
    func testAtTheLargestSizeThePreviewHasItsSampleRows() throws {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
        launchSimulatorApp()
        let settings = app.buttons["library.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 20), "no Settings button")
        settings.tap()
        XCTAssertTrue(settingsForm.waitForExistence(timeout: 20), "Settings didn't open")

        let preview = app.descendants(matching: .any)["Terminal preview"].firstMatch
        XCTAssertTrue(scrollSettings(maxDrags: 60) { preview.exists && preview.isHittable }, "no theme preview")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "theme-preview-ax5"
        shot.lifetime = .keepAlways
        add(shot)

        // Its value is "<columns> columns, <rows> rows".
        let value = try XCTUnwrap(preview.value as? String, "the preview has no grid value")
        let rows = try XCTUnwrap(
            value.split(separator: ",").last.flatMap { Int($0.split(separator: " ").first ?? "") },
            "no rows in \(value)"
        )
        XCTAssertGreaterThanOrEqual(rows, 6, "the preview holds \(value): too few rows for its sample")
    }
}
