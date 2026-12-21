import UIKit
import XCTest
@testable import VoiceMux

/// At the largest text size each tour card's words fit in the pager, under a demo that keeps its share, rather
/// than running out of the pager's fixed height and crushing the demo (was SetupTourLargeTextUITests).
@MainActor
final class SetupTourLargeTextAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testTheCardsWordsFitAtTheLargestSize() {
        AppHarness.launch(["VOICEMUX_UI_TEST_SETUP_START": "tour"], contentSize: .accessibilityExtraExtraExtraLarge)
        XCTAssertNotNil(AXDriver.waitFor("setup.tour.pager", timeout: 10), "no tour")
        // Only the composer card's own texts: the pager's hidden measuring copy of every card's words, centred in a
        // background outside the cards, always fits and must not stand in.
        var words: NSObject?
        var demo: NSObject?
        let found = AppHarness.spin(timeout: 5) {
            let texts = self.cardTexts()
            words = texts.first { ($0.accessibilityLabel ?? "").hasPrefix("Write with the full iOS keyboard") }
            demo = texts.first { ($0.accessibilityLabel ?? "").contains("128 passed") }
            return words != nil && demo != nil
        }
        guard found, let words, let demo else {
            return XCTFail("the composer card lacks its words or demo: \(cardTexts().compactMap(\.accessibilityLabel))")
        }
        // As the UI test did: scroll until the words can be hit and sit above Next.
        let reached = AppHarness.spin(timeout: 5) {
            guard let primary = AXDriver.find("setup.primary"), primary.accessibilityTraits.contains(.button) else {
                return false
            }
            if AXDriver.isHittable(words), words.accessibilityFrame.maxY < primary.accessibilityFrame.minY {
                return true
            }
            AXDriver.scrollToVisible(words)
            return false
        }
        XCTAssertTrue(reached, "the words can't be hit above Next: \(words.accessibilityFrame)")
        guard let pager = AXDriver.waitForSettled("setup.tour.pager", timeout: 3) else { return XCTFail("no pager") }
        AppHarness.attachScreenshot("tour-xxxl", to: self)

        let frame = words.accessibilityFrame
        let pagerFrame = pager.accessibilityFrame
        let demoFrame = demo.accessibilityFrame
        XCTAssertLessThanOrEqual(frame.maxY, pagerFrame.maxY + 1, "the words run out of the pager: \(frame)")
        XCTAssertGreaterThanOrEqual(demoFrame.minY, pagerFrame.minY - 1, "the demo is above the pager: \(demoFrame)")
        XCTAssertLessThanOrEqual(demoFrame.maxY, frame.minY + 1, "the demo isn't above the words: \(demoFrame)")
        XCTAssertGreaterThanOrEqual(frame.minY - pagerFrame.minY, 140, "the demo has no room above the words")
    }

    /// The composer card's static texts, as XCUITest's staticTexts of the card.
    private func cardTexts() -> [NSObject] {
        guard let card = AXDriver.find("setup.tour.card.composer") else { return [] }
        return AXDriver.elements(inside: card).filter { $0.accessibilityTraits.contains(.staticText) }
    }
}
