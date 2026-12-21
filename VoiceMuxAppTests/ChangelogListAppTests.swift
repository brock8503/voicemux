import UIKit
import XCTest
@testable import VoiceMux

/// Settings › About › What's New lists each build's changes, newest first, with the running build marked (was
/// ChangelogUITests' testWhatsNewListsBuildsNewestFirstAndMarksThisOne).
@MainActor
final class ChangelogListAppTests: XCTestCase {
    private static let fixture = #"{"version":1,"builds":["#
        + #"{"build":"486900","date":"2026-12-05T18:00:00+00:00","commit":"a","notes":["#
        + #""Say why a server or session failed, with a glyph and the fix","Add What's New to Settings"]},"#
        + #"{"build":"486794","date":"2026-12-04T20:31:00+00:00","commit":"b","notes":["#
        + #""Fade the voice screen's location row in when voice comes up late"]},"#
        + #"{"build":"486619","date":"2026-12-03T22:10:00+00:00","commit":"c","notes":[]}]}"#

    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testWhatsNewListsBuildsNewestFirstAndMarksThisOne() {
        for theme in ["dracula", "voicemuxLight"] {
            AppHarness.launch([
                "VOICEMUX_UI_TEST_THEME": theme,
                "VOICEMUX_UI_TEST_CHANGELOG": Self.fixture,
                "VOICEMUX_UI_TEST_CHANGELOG_BUILD": "486794",
            ])
            openWhatsNew()
            XCTAssertNotNil(AXDriver.waitFor("changelog.list", timeout: 5), "no list (\(theme))")
            guard let newest = AXDriver.waitForSettled("changelog.build.486900", timeout: 3),
                  let running = AXDriver.waitForSettled("changelog.build.486794", timeout: 3) else {
                return XCTFail("a build is missing (\(theme))")
            }
            XCTAssertLessThan(newest.accessibilityFrame.minY, running.accessibilityFrame.minY, "not newest first")
            let runningLabel = running.accessibilityLabel ?? "", newestLabel = newest.accessibilityLabel ?? ""
            // iOS 18 gives the mark in capitals ("THIS BUILD").
            XCTAssertTrue(runningLabel.localizedCaseInsensitiveContains("This build"), runningLabel)
            XCTAssertFalse(newestLabel.localizedCaseInsensitiveContains("This build"), newestLabel)
            XCTAssertFalse(
                AXDriver.findAllByLabel { $0 == "Add What's New to Settings" }.isEmpty, "a note is missing (\(theme))"
            )
            AppHarness.attachScreenshot("whats-new-\(theme)", to: self)
            AppHarness.tearDown()
        }
    }

    /// Home's gear, then the What's New row, by touch.
    private func openWhatsNew() {
        XCTAssertNotNil(AXDriver.waitForSettled("library.settings", timeout: 20), "no Settings button")
        XCTAssertTrue(TouchDriver.tap("library.settings"))
        XCTAssertNotNil(AXDriver.waitFor("settings.form", timeout: 20), "Settings didn't open")
        guard let link = AXDriver.scroll("settings.form", untilFinds: "settings.changelog") else {
            return XCTFail("no What's New row")
        }
        AXDriver.scrollToVisible(link)
        guard let settled = AXDriver.waitForSettled("settings.changelog", timeout: 2) else { return XCTFail("moved") }
        XCTAssertTrue(settled.accessibilityTraits.contains(.button), "the What's New row isn't a button")
        XCTAssertTrue(AXDriver.isHittable(settled), "the What's New row isn't hittable")
        XCTAssertTrue(TouchDriver.tap("settings.changelog"))
    }
}
