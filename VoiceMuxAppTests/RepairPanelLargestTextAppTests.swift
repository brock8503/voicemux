import UIKit
import XCTest
@testable import VoiceMux

/// At the largest text size the terminal's repair panel wraps its title instead of cutting it short, and its
/// message grows with the text size; at the standard size the title keeps one line and the message its body size.
/// (RepairPanelLargestTextUITests' wrap test, moved in process: the saved session opened by a real touch. The
/// longest panel's buttons, upright and on its side, stay in XCUI.)
@MainActor
final class RepairPanelLargestTextAppTests: XCTestCase {
    private static let title = "Can’t reach the server"

    override func setUp() async throws {
        // Check and photograph both sizes even when the first one fails.
        continueAfterFailure = true
    }

    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testTheRepairPanelWrapsItsTitleAndGrowsItsMessageAtTheLargestTextSize() {
        let largest = panelText(size: .accessibilityExtraExtraExtraLarge, tag: "ax5")
        AppHarness.tearDown()
        let standard = panelText(size: .large, tag: "standard")
        guard let largest, let standard else { return }

        // One line of the title at the largest size is 59 pt tall; cut short, it stays one line.
        XCTAssertGreaterThan(largest.title.height, 59 * 1.5, "the title stayed on one line at \(largest.title)")
        XCTAssertGreaterThan(
            largest.message.height, standard.message.height * 1.5,
            "the message didn't grow: \(largest.message) at the largest size, \(standard.message) at the standard"
        )
        XCTAssertLessThan(standard.title.height, 30, "the title took more than one line at \(standard.title)")
        // Title (title3) and message (body) both follow the terminal-matched scale, so a message line is 17/20 of
        // the title's one line, and the message is a whole number of those lines however long it is.
        let line = standard.title.height * 17 / 20
        let lines = max((standard.message.height / line).rounded(), 1)
        XCTAssertEqual(
            standard.message.height, lines * line, accuracy: line * 0.2,
            "the message isn't body-sized at the standard size: \(standard.message), title \(standard.title)"
        )
    }

    // MARK: Helpers

    /// The panel's title and message frames for a server that can't be reached, at the given text size.
    private func panelText(
        size: UIContentSizeCategory, tag: String
    ) -> (title: CGRect, message: CGRect)? {
        var environment = AppHarness.seededServerEnvironment
        environment["VOICEMUX_UI_TEST_THEME"] = "dracula"
        environment["VOICEMUX_DEBUG_SERVER_HOST"] = "example.com"
        environment["VOICEMUX_UI_TEST_SERVER_FAILURE"] = "unreachable"
        AppHarness.launch(environment, contentSize: size)
        XCTAssertTrue(TouchDriver.tap("library.session.resume", timeout: 5), "\(tag): no saved session")
        XCTAssertTrue(AppHarness.spin(timeout: 10) { !self.panelTexts.isEmpty }, "\(tag): no repair panel")
        AppHarness.spin(timeout: 0.6)
        AppHarness.attachScreenshot("repair-panel-\(tag)", to: self)

        let shown = panelTexts
        guard let title = shown.first(where: { $0.accessibilityLabel == Self.title }),
              let message = shown.first(where: { $0.accessibilityLabel?.hasPrefix("Check") == true }) else {
            XCTFail("\(tag): missing repair panel title or advice")
            return nil
        }
        return (title.accessibilityFrame, message.accessibilityFrame)
    }

    /// Match the same static texts as the original UI query, not the panel or its buttons.
    private var panelTexts: [NSObject] {
        AXDriver.findAll { $0 == "terminal.status.failed" }.filter { $0.accessibilityTraits.contains(.staticText) }
    }
}
