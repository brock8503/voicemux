import UIKit
import XCTest
@testable import VoiceMux

/// Pictures dropped on the terminal join the composer's draft as attachments, with the composer opened for them (was
/// ComposerDropUITests). The app drops them itself (`VOICEMUX_DEBUG_COMPOSER_DROP`) through the handler a drop
/// reaches; the first ten in order and the notice for the rest are unit tests: ComposerDropItemsTests.
@MainActor
final class ComposerDropAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testADropOnTheClosedComposerOpensItAndAttachesEachPicture() {
        var environment = AppHarness.seededServerEnvironment
        environment["VOICEMUX_DEBUG_COMPOSER_DROP"] = "3"
        AppHarness.launch(environment)
        XCTAssertTrue(TouchDriver.tap("library.session.resume", timeout: 15), "the library never showed its resume row")
        XCTAssertNotNil(AXDriver.waitFor("terminal.screen", timeout: 15), "the terminal never opened")

        XCTAssertNotNil(AXDriver.waitFor("terminal.composer.field", timeout: 5), "The drop opens the composer.")
        XCTAssertTrue(AXDriver.textInput("terminal.composer.field") is UITextView, "the composer isn't a text view")
        var chips: [NSObject] = []
        let attached = AppHarness.spin(timeout: 15) {
            // Buttons, as the UI test's query: a chip's own parts can carry its label too.
            chips = AXDriver.findAllByLabel { $0.hasPrefix("Preview Dropped") }
                .filter { $0.accessibilityTraits.contains(.button) }
            return chips.count == 3
        }
        XCTAssertTrue(attached, "Each dropped picture is an attachment: \(chips.compactMap(\.accessibilityLabel))")
        // The line of text dropped with them is not an attachment, and not typed into the draft either.
        let draft = (AXDriver.textInput("terminal.composer.field") as? UITextView)?.text ?? ""
        XCTAssertFalse(draft.contains("a line of text"), "the draft took the text: \(draft)")
        AppHarness.waitForTransitions()
        AppHarness.attachScreenshot("composer-drop-3", to: self)
    }
}
