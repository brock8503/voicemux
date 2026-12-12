import XCTest

/// Home's server rows and Settings push by value, their pages built only when pushed; each still opens, goes back
/// to Home, and opens again.
final class HomeNavigationUITests: VoiceMuxUITestCase {
    func testHomeServerRowAndSettingsOpenAndComeBack() {
        app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
        app.launch()

        let server = app.descendants(matching: .any).matching(identifier: "library.server.row").firstMatch
        let settings = app.buttons["library.settings"]
        let home = app.navigationBars["Home"]
        XCTAssertTrue(server.waitForExistence(timeout: 5))

        for round in 1...2 {
            server.tap()
            XCTAssertTrue(home.waitForNonExistence(timeout: 5), "round \(round): the server row didn't open its page")
            XCTAssertTrue(
                app.navigationBars.staticTexts["UI Test Server"].waitForExistence(timeout: 5),
                "round \(round): not the server's page"
            )
            app.navigationBars.buttons.element(boundBy: 0).tap()
            XCTAssertTrue(server.waitForExistence(timeout: 5), "round \(round): back didn't return to Home")

            settings.tap()
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5), "round \(round): no Settings")
            app.navigationBars["Settings"].buttons.element(boundBy: 0).tap()
            XCTAssertTrue(server.waitForExistence(timeout: 5), "round \(round): back from Settings didn't return")
        }
    }
}
