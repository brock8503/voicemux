import XCTest

/// Edit Session shows the session's server as a summary row. At the largest text size its name and address wrap
/// instead of being cut to "UI Test Serv..." and "tester@e...mple.com"; at the standard size each stays on one line.
final class EditSessionServerRowLargeTextUITests: VoiceMuxUITestCase {
    func testTheServerRowWrapsAtTheLargestTextSize() {
        let standard = serverRowFrame(size: "UICTContentSizeCategoryL")
        let largest = serverRowFrame(size: "UICTContentSizeCategoryAccessibilityXXXL")

        XCTAssertLessThan(standard.height, 80, "the row grew at the standard size: \(standard)")
        // Cut to one line each, the row was about 118 pt tall at this size; wrapped, the name and the address
        // each take a second line.
        XCTAssertGreaterThan(largest.height, 150, "the server row stayed one line each at the largest size: \(largest)")
        XCTAssertLessThanOrEqual(largest.maxX, app.windows.firstMatch.frame.maxX + 1, "the row ran off the window")
    }

    private func serverRowFrame(size: String) -> CGRect {
        app.terminate()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", size]
        app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
        app.launch()

        let session = app.descendants(matching: .any).matching(identifier: "library.session.resume").firstMatch
        XCTAssertTrue(session.waitForExistence(timeout: 10), "no session row")
        session.swipeLeft()
        let edit = app.buttons["Edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5), "no Edit action")
        edit.tap()
        XCTAssertTrue(app.textFields["connection.session"].waitForExistence(timeout: 5), "Edit Session didn't open")

        // The row combines its name and address into one text: matching both keeps this off the address alone, and
        // static texts only keeps it off Home's server row, which the sheet covers but XCUI still lists.
        let row = app.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@ AND label CONTAINS %@", "UI Test Server", "tester@example.com"
        )).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no server row: \(app.debugDescription)")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "edit-session-server-\(size)"
        shot.lifetime = .keepAlways
        add(shot)
        return row.frame
    }
}
