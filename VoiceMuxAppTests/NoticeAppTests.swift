import UIKit
import XCTest
@testable import VoiceMux

/// A problem that stays until it is fixed shows as a Notice on the server page, photographed in a dark and a light
/// theme (was NoticeUITests' screen tests). The add-server form's stays in NoticeUITests: its Save is a toolbar
/// button, which accessibility can't activate in process.
@MainActor
final class NoticeAppTests: XCTestCase {
    private static let themes = ["dracula", "voicemuxLight"]

    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testAnUnreachableServerShowsANoticeWithTryAgainAndEditServer() {
        for theme in Self.themes {
            launchUnreachable(theme: theme)
            guard let retry = AXDriver.waitFor("library.server.retry", timeout: 5) else {
                XCTFail("no Try Again")
                continue
            }
            XCTAssertEqual(retry.accessibilityLabel, "Try Again")
            XCTAssertEqual(AXDriver.find("library.server.check-failed.edit")?.accessibilityLabel, "Edit Server")
            XCTAssertEqual(
                AXDriver.find("library.server.check-failed.title")?.accessibilityLabel, "Can’t reach the server"
            )
            AppHarness.attachScreenshot("server-unreachable-\(theme)", to: self)

            AXDriver.tap("library.server.check-failed.edit")
            XCTAssertNotNil(AXDriver.waitFor("connection.host", timeout: 5), "Edit Server didn't open")
        }
    }

    /// At the largest text size the actions sit one under the other, each whole and clear of the line.
    func testANoticeWrapsItsActionsAtAX5() {
        launchUnreachable(theme: nil, contentSize: .accessibilityExtraExtraExtraLarge)
        guard let retry = AXDriver.waitFor("library.server.retry", timeout: 5),
              let edit = AXDriver.find("library.server.check-failed.edit"),
              let line = AXDriver.find("library.server.check-failed.line") else {
            return XCTFail("no notice")
        }
        AXDriver.scrollToVisible(edit)
        XCTAssertTrue(AXDriver.isHittable(retry), "Try Again is covered: \(retry.accessibilityFrame)")
        XCTAssertTrue(AXDriver.isHittable(edit), "Edit Server is covered: \(edit.accessibilityFrame)")
        XCTAssertFalse(retry.accessibilityFrame.intersects(edit.accessibilityFrame), "the actions overlap")
        XCTAssertFalse(retry.accessibilityFrame.intersects(line.accessibilityFrame), "Try Again overlaps the line")
        XCTAssertGreaterThan(edit.accessibilityFrame.minY, retry.accessibilityFrame.minY, "the actions didn't stack")
        AppHarness.attachScreenshot("server-unreachable-ax5-default", to: self)
    }

    private func launchUnreachable(theme: String?, contentSize: UIContentSizeCategory? = nil) {
        var environment = AppHarness.seededServerEnvironment
        environment["VOICEMUX_UI_TEST_SERVER_FAILURE"] = "unreachable"
        if let theme { environment["VOICEMUX_UI_TEST_THEME"] = theme }
        AppHarness.launch(environment, contentSize: contentSize)
        XCTAssertTrue(AXDriver.tap("library.server.row", timeout: 5), "no server row")
    }
}
