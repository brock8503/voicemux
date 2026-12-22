import UIKit
import XCTest
@testable import VoiceMux

/// Home's server row: swipe actions on both edges and confirmation before deletion. New Session stays in XCUI.
@MainActor
final class ServerRowsAppTests: XCTestCase {
    /// The UI tests' seeded server, with no name or session named.
    private static let seededServer = [
        "VOICEMUX_DEBUG_SEED_CONNECTION": "1",
        "VOICEMUX_DEBUG_SERVER_HOST": "example.com",
        "VOICEMUX_DEBUG_SERVER_USERNAME": "tester",
        "VOICEMUX_DEBUG_SERVER_PASSWORD": "password"
    ]

    override func tearDown() async throws {
        await MainActor.run {
            defer { AppHarness.tearDown() }
            // A failure between opening the confirmation and tapping an action can leave the alert up.
            guard let window = AppHarness.root else { return }
            AppHarness.waitForTransitions()
            window.endEditing(true)
            let root = window.rootViewController
            if AXDriver.alert(timeout: 0) != nil {
                AXDriver.tapAlertAction("Cancel")
            }
            let cleared = AppHarness.spin(timeout: 3) {
                root?.presentedViewController == nil && AXDriver.alert(timeout: 0) == nil
            }
            if !cleared {
                root?.dismiss(animated: false)
                XCTFail("server row teardown left a presentation open")
            }
        }
    }

    /// A server row swipes on both edges to glyph-only buttons that VoiceOver still names, and Home has no way to
    /// reorder servers.
    func testServerRowSwipesShowGlyphOnlyActionsAndHomeHasNoReorder() {
        launchHome()
        XCTAssertNil(AXDriver.find("library.servers.edit"), "Home still offers to reorder servers")

        XCTAssertTrue(swipeRight())
        assertAction("New Session")
        XCTAssertFalse(showsText("New Session"), "the leading swipe shows its title")
        XCTAssertTrue(swipeLeft())
        XCTAssertTrue(AXDriver.waitForAbsence("New Session", timeout: 2), "the leading swipe stayed open")

        XCTAssertTrue(swipeLeft())
        assertAction("Delete")
        Sched2.button("Resume", timeout: 0)
        XCTAssertFalse(showsText("Delete"), "the trailing swipe shows its titles")
    }

    private func assertAction(_ title: String, line: UInt = #line) {
        let action = AXDriver.waitForSettled(title, timeout: 2)
        XCTAssertTrue(action.map { Sched2.isButton($0) } == true, "no \(title) button", line: line)
    }

    private func requireAlertAction(_ title: String, line: UInt = #line) throws {
        let alert = try XCTUnwrap(AXDriver.alert(timeout: 2), "Delete didn't ask first", line: line)
        XCTAssertEqual(alert.preferredStyle, .alert, line: line)
        let action = try XCTUnwrap(alert.actions.first { $0.title == title }, "no \(title) action", line: line)
        XCTAssertTrue(action.isEnabled, "\(title) is disabled", line: line)
    }

    func testDeleteServerAsksFirst() throws {
        launchHome()

        XCTAssertTrue(swipeLeft())
        assertAction("Delete")
        XCTAssertTrue(TouchDriver.tap("Delete", timeout: 2))
        try requireAlertAction("Cancel")
        XCTAssertNotNil(AXDriver.find("library.server.row"), "The server should stay until the deletion is confirmed.")

        XCTAssertTrue(AXDriver.tapAlertAction("Cancel"))
        XCTAssertTrue(AppHarness.spin(timeout: 2) { AXDriver.alert(timeout: 0) == nil }, "the alert stayed")
        XCTAssertNotNil(AXDriver.find("library.server.row"), "Cancelling should keep the server.")

        XCTAssertTrue(swipeLeft())
        assertAction("Delete")
        XCTAssertTrue(TouchDriver.tap("Delete", timeout: 2))
        try requireAlertAction("Delete")
        XCTAssertTrue(AXDriver.tapAlertAction("Delete"))
        Sched2.button("library.empty.add-server", timeout: 5)
    }

    // MARK: - Helpers

    private func launchHome() {
        AppHarness.launch(Self.seededServer)
        XCTAssertNotNil(AXDriver.waitForSettled("library.server.row", timeout: 5), "no server row")
    }

    /// Slow swipes along the row, to its actions and not past them, as XCUITest's swipeLeft and swipeRight.
    private func swipeLeft() -> Bool {
        TouchDriver.swipe("library.server.row", from: 0.9, to: 0.4)
    }

    private func swipeRight() -> Bool {
        TouchDriver.swipe("library.server.row", from: 0.1, to: 0.6)
    }

    /// Whether `text` is drawn as words on screen, as XCUITest's staticTexts finds it: a shown label view with that
    /// text, or an accessibility element with that label and the static text trait.
    private func showsText(_ text: String) -> Bool {
        let screen = AppHarness.root?.bounds ?? .zero
        var found = false
        func walk(_ view: UIView) {
            guard !found, !view.isHidden, view.alpha > 0 else { return }
            if let label = view as? UILabel, label.text == text,
               label.convert(label.bounds, to: nil).intersects(screen), !label.bounds.isEmpty {
                found = true
                return
            }
            view.subviews.forEach(walk)
        }
        AppHarness.touchableWindows.forEach(walk)
        let element = AXDriver.findAllByLabel { $0 == text }.contains { $0.accessibilityTraits.contains(.staticText) }
        return found || element
    }
}
