import UIKit
import XCTest
@testable import VoiceMux

/// At the largest text size, Settings > Shortcuts keeps its rows readable: a collection's glyph grows with the
/// title beside it, as Home's do, rather than staying a speck; and Add Collection's title wraps beside its plus
/// rather than running back under it.
@MainActor
final class ShortcutsListLargestTextAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testACollectionsGlyphGrowsWithItsTitle() {
        openShortcuts()
        guard let row = AXDriver.findAllByLabel({ $0.hasPrefix("Shell") })
            .max(by: { $0.accessibilityFrame.width < $1.accessibilityFrame.width }) else {
            return XCTFail("no Shell row")
        }
        // The glyph is hidden from VoiceOver (the row reads its title), so it is found by its symbol's identifier,
        // Shell's "terminal", within the row: XCUITest lists hidden elements, the app's own tree keeps them too.
        let rowFrame = row.accessibilityFrame
        guard let glyph = AXDriver.findAll(where: { $0 == "terminal" })
            .first(where: { rowFrame.contains($0.accessibilityFrame) }) else {
            return XCTFail("no glyph in the Shell row")
        }
        // Its title is about 50 points tall at this size; at the usual size the glyph is about 20 wide.
        let frame = glyph.accessibilityFrame
        XCTAssertGreaterThanOrEqual(frame.width, 36, "the glyph stayed small: \(frame)")
    }

    func testAddCollectionsTitleWrapsBesideItsPlus() {
        openShortcuts()
        guard let add = AXDriver.waitFor("shortcuts.collections.add", timeout: 5) else {
            return XCTFail("no Add Collection")
        }
        let inside = elements(inside: add)
        // By its symbol's identifier: a Label's icon isn't marked as an image, the wrapped layout's Image is.
        let addFrame = add.accessibilityFrame
        guard let plus = AXDriver.findAll(where: { $0 == "plus" })
            .first(where: { addFrame.contains($0.accessibilityFrame) }) else {
            return XCTFail("no plus")
        }
        // Wrapped beside the plus, the title's lines start right of it, so the button's text is never left of it.
        let texts = inside.filter { $0.accessibilityTraits.contains(.staticText) && $0 !== plus }
        XCTAssertFalse(texts.isEmpty, "no title")
        for text in texts {
            XCTAssertGreaterThanOrEqual(
                text.accessibilityFrame.minX, plus.accessibilityFrame.maxX - 1,
                "the title runs under the plus: \(text.accessibilityFrame), \(plus.accessibilityFrame)"
            )
        }
    }

    // MARK: - Helpers

    private func openShortcuts() {
        AppHarness.launch(AppHarness.seededServerEnvironment, contentSize: .accessibilityExtraExtraExtraLarge)
        // Home's gear is a toolbar item, which accessibility's activation doesn't press: a real touch.
        XCTAssertNotNil(AXDriver.waitForSettled("library.settings", timeout: 20), "no Settings button")
        XCTAssertTrue(TouchDriver.tap("library.settings"))
        XCTAssertNotNil(AXDriver.waitFor("settings.form", timeout: 20), "Settings didn't open")
        XCTAssertNotNil(AXDriver.scroll("settings.form", untilFinds: "settings.shortcuts"), "no Shortcuts row")
        XCTAssertTrue(TouchDriver.tap("settings.shortcuts"))
        XCTAssertNotNil(AXDriver.navigationBar("Shortcuts", timeout: 5), "Shortcuts didn't open")
        AppHarness.attachScreenshot("shortcuts-largest-text", to: self)
    }

    /// The accessibility elements drawn within `container` (a row's glyph and title), not the container itself.
    private func elements(inside container: NSObject) -> [NSObject] {
        let frame = container.accessibilityFrame.insetBy(dx: -1, dy: -1)
        return AXDriver.findAllByLabel { _ in true }.filter {
            $0 !== container && frame.contains($0.accessibilityFrame) && $0.accessibilityFrame != frame
        }
    }
}
