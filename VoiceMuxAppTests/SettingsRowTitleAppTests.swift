import UIKit
import XCTest
@testable import VoiceMux

/// At the accessibility text sizes a Settings link row with an icon gives its title the row's full width, so a
/// one-word title such as Shortcuts stays whole instead of breaking mid-word beside the icon and the chevron.
/// (SettingsRowTitleUITests, moved in process.)
@MainActor
final class SettingsRowTitleAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testAtTheLargestSizeShortcutsStaysOneWord() {
        openSettings()
        guard let row = reveal("settings.shortcuts") else { return XCTFail("no Shortcuts row") }
        XCTAssertTrue(Sched2.isButton(row), "Shortcuts isn't a button")
        AppHarness.attachScreenshot("shortcuts-ax5", to: self)
        // The row's label is its title alone, without the icon's symbol name ("keyboard, Shortcuts").
        XCTAssertEqual(row.accessibilityLabel, "Shortcuts", "the row's label is more than its title")
        guard let title = text("Shortcuts", inside: row) else { return XCTFail("the row has no Shortcuts title") }
        // The face is monospaced: nine letters on one line are about four times as wide as tall; broken onto
        // two lines they are about two and a half times as wide.
        let frame = title.accessibilityFrame
        XCTAssertGreaterThan(frame.width, frame.height * 3, "Shortcuts broke onto more than one line: \(frame)")
        XCTAssertLessThanOrEqual(row.accessibilityFrame.maxX, (AppHarness.root?.bounds.maxX ?? 0) + 0.5,
                                 "the row runs off")
    }

    /// A setup row's badge is a chip: at the largest size it stays one line under the title instead of breaking
    /// "not set up" a word a line beside it (flex-ba tf113, settings-ax5-11.png).
    func testAtTheLargestSizeASetupBadgeStaysOneLine() {
        openSettings()
        guard let row = reveal("settings.setup.voice") else { return XCTFail("no Set up voice row") }
        AppHarness.attachScreenshot("setup-voice-ax5", to: self)
        XCTAssertEqual(row.accessibilityValue, "not set up")
        guard let badge = text("not set up", inside: row) else {
            return XCTFail("the row lists no badge text: \(AXDriver.labels(inside: row))")
        }
        // Ten letters of the monospaced face on one line are about six times as wide as tall; a word a line, under
        // two.
        let frame = badge.accessibilityFrame
        XCTAssertGreaterThan(frame.width, frame.height * 3, "the badge wrapped: \(frame)")
    }

    // MARK: - Helpers

    private func openSettings() {
        AppHarness.launch(AppHarness.seededServerEnvironment, contentSize: .accessibilityExtraExtraExtraLarge)
        Sched2.openSettingsFromHome()
    }

    /// `key`'s row, scrolled whole into view, as XCUITest's drags until it is tappable do.
    private func reveal(_ key: String) -> NSObject? {
        guard let row = AXDriver.scroll("settings.form", untilFinds: key) else { return nil }
        AXDriver.scrollToVisible(row)
        guard let settled = AXDriver.waitForSettled(key, timeout: 2), let window = AppHarness.root else { return nil }
        let frame = window.convert(settled.accessibilityFrame, from: nil)
        XCTAssertGreaterThanOrEqual(frame.minY, window.bounds.minY)
        XCTAssertLessThanOrEqual(frame.maxY, window.bounds.maxY - 34)
        XCTAssertTrue(AXDriver.isHittable(settled), "\(key) isn't tappable: \(frame)")
        return settled
    }

    /// The text labelled `label` drawn within `container`: a row's own text, not the row.
    private func text(_ label: String, inside container: NSObject) -> NSObject? {
        AXDriver.elements(inside: container).first {
            $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.staticText)
        }
    }
}
