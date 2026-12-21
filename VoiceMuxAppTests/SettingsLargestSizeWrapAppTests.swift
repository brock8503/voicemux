import UIKit
import XCTest
@testable import VoiceMux

/// At the largest text size, Settings' words break between words or not at all: never mid-word beside an icon,
/// a stepper or a chevron. The face is monospaced, so a line of n letters is about n / 2 times as wide as tall,
/// and a word broken over lines shows as a frame much narrower for its height.
/// (SettingsLargestSizeWrapUITests, moved in process.)
@MainActor
final class SettingsLargestSizeWrapAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run {
            AppHarness.tearDown()
            // A failed send's launch planted history.json; later tests start from none.
            try? FileManager.default.removeItem(at: ComposerHistoryStore.defaultDirectory)
        }
    }

    func testAcknowledgementsStaysOneWord() {
        openSettings()
        guard let row = reveal("settings.acknowledgements", as: .button) else {
            return XCTFail("no Acknowledgements row")
        }
        AppHarness.attachScreenshot("acknowledgements-ax5", to: self)
        // Sixteen letters: about eight times as wide as tall on one line, under three broken over two. A word
        // cut short ("Acknowledgemen…") is one line too, and its label still reads whole: the screenshot shows it.
        assertOneLine(text("Acknowledgements", inside: row), widthOverHeight: 5, "Acknowledgements")
        assertOnTheWindow(row, "the row runs off")
    }

    func testShellHistoryCountStaysOnOneLine() {
        openSettings()
        guard reveal("settings.shellHistoryLimit", as: .adjustable) != nil else {
            return XCTFail("no Shell History stepper")
        }
        AppHarness.attachScreenshot("shell-history-ax5", to: self)
        let count = staticText("Last 50 commands")
        // Sixteen characters: about eight times as wide as tall on one line.
        assertOneLine(count, widthOverHeight: 5, "the command count")
        guard let title = staticText("Shell History") else { return XCTFail("no Shell History title") }
        XCTAssertEqual(count?.accessibilityFrame.minX ?? -1, title.accessibilityFrame.minX, accuracy: 1,
                       "the count doesn't line up under the title")
    }

    func testAFailedSendsBadgeStaysOnOneLine() {
        openSettings(environment: ["VOICEMUX_UI_TEST_COMPOSER_HISTORY": "failed"])
        guard reveal("settings.composer-history", as: .button) != nil else { return XCTFail("no Composer History row") }
        XCTAssertTrue(TouchDriver.tap("settings.composer-history"))
        guard let entry = AXDriver.waitForSettled("composer-history.entry", timeout: 5) else {
            return XCTFail("the seeded message isn't in the history")
        }
        XCTAssertTrue(isButton(entry), "the history entry isn't a button")
        XCTAssertEqual(entry.accessibilityValue, "Failed to send")
        AppHarness.attachScreenshot("composer-history-failed-ax5", to: self)
        // "Failed to send", fourteen characters: about seven times as wide as tall on one line, about one
        // broken over three ("Faile", "d to", "send").
        assertOneLine(text("Failed to send", inside: entry), widthOverHeight: 4, "the Failed to send badge")
    }

    // MARK: - Helpers

    private func openSettings(environment: [String: String] = [:]) {
        AppHarness.launch(
            AppHarness.seededServerEnvironment.merging(environment) { _, new in new },
            contentSize: .accessibilityExtraExtraExtraLarge
        )
        // Home's gear is a toolbar item, which accessibility's activation doesn't press: a real touch.
        guard let gear = AXDriver.waitForSettled("library.settings", timeout: 20) else {
            return XCTFail("no Settings button")
        }
        XCTAssertTrue(isButton(gear), "Settings isn't a button")
        XCTAssertTrue(TouchDriver.tap("library.settings"))
        XCTAssertNotNil(AXDriver.waitFor("settings.form", timeout: 20), "Settings didn't open")
    }

    /// `key`'s row, scrolled whole into view until it can be hit, as XCUITest's drags until it is tappable do, and
    /// of `trait`'s kind (`.button` as `buttons`, `.adjustable` as `steppers` find it).
    private func reveal(
        _ key: String, as trait: UIAccessibilityTraits, file: StaticString = #filePath, line: UInt = #line
    ) -> NSObject? {
        guard let row = AXDriver.scroll("settings.form", untilFinds: key) else { return nil }
        AXDriver.scrollToVisible(row)
        guard let settled = AXDriver.waitForSettled(key, timeout: 2) else { return nil }
        let frame = settled.accessibilityFrame
        if trait == .button {
            let window = AppHarness.root?.accessibilityFrame ?? .zero
            XCTAssertGreaterThanOrEqual(frame.minY, window.minY, file: file, line: line)
            XCTAssertLessThanOrEqual(frame.maxY, window.maxY - 34, file: file, line: line)
            XCTAssertTrue(AXDriver.isHittable(settled), "\(key) can't be hit: \(frame)", file: file, line: line)
            XCTAssertTrue(isButton(settled), "\(key) isn't a button", file: file, line: line)
            return settled
        }
        let form = AXDriver.find("settings.form")?.accessibilityFrame ?? .zero
        XCTAssertTrue(form.contains(frame), "stepper outside Settings: \(frame)", file: file, line: line)
        // The id can sit on a container whose element of that kind is inside it. In process a SwiftUI stepper reads
        // as its Increment and Decrement buttons on the row, not as one adjustable element.
        let parts = [settled] + AXDriver.elements(inside: settled)
        let onRow = AXDriver.findAllByLabel { $0.hasSuffix("crement") }.filter {
            frame.contains(CGPoint(x: $0.accessibilityFrame.midX, y: $0.accessibilityFrame.midY))
        }
        let labels = (parts + onRow).filter { $0.accessibilityTraits.contains(.button) }
            .compactMap(\.accessibilityLabel)
        let isStepper = labels.contains { $0.hasSuffix("Increment") } && labels.contains { $0.hasSuffix("Decrement") }
        // A slider is adjustable too. Require a stepper or its pair of buttons on this row.
        let kind = parts.contains { $0 is UIStepper } || isStepper
        XCTAssertTrue(kind, "\(key) isn't of the expected kind: \(labels)", file: file, line: line)
        return settled
    }

    private func isButton(_ element: NSObject) -> Bool {
        element is UIButton || element.accessibilityTraits.contains(.button)
            || AXDriver.elements(inside: element).contains { $0.accessibilityTraits.contains(.button) }
    }

    /// The text labelled `label` drawn within `container`: a row's own text, not the row.
    private func text(_ label: String, inside container: NSObject) -> NSObject? {
        let frame = container.accessibilityFrame.insetBy(dx: -1, dy: -1)
        return AXDriver.findAllByLabel { $0 == label }.first {
            $0 !== container && $0.accessibilityTraits.contains(.staticText) && frame.contains($0.accessibilityFrame)
        }
    }

    /// The first text labelled `label` in Settings' form, as `settingsForm.staticTexts[label]` finds it.
    private func staticText(_ label: String) -> NSObject? {
        guard let form = AXDriver.find("settings.form") else { return nil }
        return AXDriver.elements(inside: form).first {
            $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.staticText)
        }
    }

    private func assertOneLine(
        _ text: NSObject?, widthOverHeight: CGFloat, _ what: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        guard let frame = text?.accessibilityFrame else { return XCTFail("no \(what)", file: file, line: line) }
        XCTAssertGreaterThan(frame.width, frame.height * widthOverHeight,
                             "\(what) broke onto more than one line: \(frame)", file: file, line: line)
    }

    private func assertOnTheWindow(_ row: NSObject, _ message: String, file: StaticString = #filePath,
                                   line: UInt = #line) {
        let maxX = AppHarness.root?.bounds.maxX ?? 0
        XCTAssertLessThanOrEqual(row.accessibilityFrame.maxX, maxX + 0.5, message, file: file, line: line)
    }
}
