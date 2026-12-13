import XCTest

/// At the largest text size a server's session count on Home moves under its address, as a recent session's time
/// does, so the name and address aren't squeezed into a narrow column beside a trailing number.
final class HomeServerRowLargeTextUITests: VoiceMuxUITestCase {
    func testTheSessionCountGoesUnderTheAddressAtTheLargestTextSize() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
        app.launch()

        let row = app.descendants(matching: .any)["library.server.row"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        for _ in 0..<3 where !row.isHittable { app.swipeUp() }
        let address = row.staticTexts["tester@example.com"]
        let count = row.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "1 session")).firstMatch
        XCTAssertTrue(count.waitForExistence(timeout: 5), "no session count: \(row.debugDescription)")
        XCTAssertTrue(address.exists, "no address: \(row.debugDescription)")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "server-row-xxxl"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertGreaterThanOrEqual(
            count.frame.minY,
            address.frame.maxY - 1,
            "the count isn't under the address: \(count.frame) \(address.frame)"
        )
    }
}
