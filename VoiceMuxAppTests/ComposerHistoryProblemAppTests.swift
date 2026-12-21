import UIKit
import XCTest
@testable import VoiceMux

/// Composer History says when it couldn't read the earlier history, at its top, with Try Again (was
/// ComposerHistoryProblemUITests).
@MainActor
final class ComposerHistoryProblemAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run {
            AppHarness.tearDown()
            // The launch planted an unreadable history file; later tests start from none.
            try? FileManager.default.removeItem(at: ComposerHistoryStore.defaultDirectory)
        }
    }

    func testUnreadableEarlierHistoryShowsANoticeAtTheTop() {
        AppHarness.launch(["VOICEMUX_UI_TEST_COMPOSER_HISTORY": "unreadable"])
        XCTAssertNotNil(AXDriver.waitForSettled("library.settings", timeout: 20), "no Settings button")
        XCTAssertTrue(TouchDriver.tap("library.settings"))
        XCTAssertNotNil(AXDriver.waitFor("settings.form", timeout: 20), "Settings didn't open")
        guard let link = reach("settings.composer-history") else { return XCTFail("no Composer History row") }
        XCTAssertTrue(link.accessibilityTraits.contains(.button), "the Composer History row isn't a button")
        tap(link)

        XCTAssertNotNil(AXDriver.waitFor("composer-history.problem", timeout: 5), "no notice for an unreadable history")
        XCTAssertEqual(
            AXDriver.find("composer-history.problem.title")?.accessibilityLabel, "Couldn’t read your earlier history"
        )
        guard let retry = AXDriver.waitForSettled("composer-history.problem.retry", timeout: 2) else {
            return XCTFail("no Try Again")
        }
        XCTAssertTrue(retry.accessibilityTraits.contains(.button), "Try Again isn't a button")
        XCTAssertTrue(AXDriver.isHittable(retry), "Try Again isn't hittable")
        tap(retry)
        AppHarness.spin(timeout: 1)
        XCTAssertNotNil(AXDriver.find("composer-history.problem"), "a history that still doesn't read lost its notice")
        XCTAssertNotNil(AXDriver.find("composer-history.empty"), "the empty-history line went missing")
    }

    /// A finger on the middle of `element`, once nothing is moving.
    private func tap(_ element: NSObject) {
        AppHarness.waitForTransitions()
        let frame = element.accessibilityFrame
        TouchDriver.tap(at: CGPoint(x: frame.midX, y: frame.midY))
    }

    /// `key`'s element once the form has made it, scrolled whole on screen and hittable; nil otherwise.
    private func reach(_ key: String) -> NSObject? {
        guard let element = AXDriver.scroll("settings.form", untilFinds: key) else { return nil }
        AXDriver.scrollToVisible(element)
        guard let settled = AXDriver.waitForSettled(key, timeout: 2) else { return nil }
        XCTAssertTrue(AXDriver.isHittable(settled), "\(key) isn't hittable")
        return settled
    }
}
