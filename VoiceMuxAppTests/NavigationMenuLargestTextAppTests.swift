import UIKit
import XCTest
@testable import VoiceMux

/// The navigation menu's split row at the largest text size (replaces
/// NavigationMenuSplitLargestTextUITests, proven by mutation).
@MainActor
final class NavigationMenuLargestTextAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    /// At the largest text size Split Right and Split Down show their icons alone, not "Spli…", and keep their names.
    func testSplitShowsItsIconsAndKeepsItsNamesAtTheLargestText() {
        let words = openPanes(contentSize: .accessibilityExtraExtraExtraLarge)
        XCTAssertEqual(AXDriver.find("terminal.navigation.split-right")?.accessibilityLabel, "Split Right")
        XCTAssertEqual(AXDriver.find("terminal.navigation.split-down")?.accessibilityLabel, "Split Down")
        XCTAssertFalse(words.contains { $0.hasPrefix("Spli") && $0.hasSuffix("…") }, "a split word is cut: \(words)")
        XCTAssertFalse(words.contains("Split Right"), "Split Right's word shows where it doesn't fit: \(words)")
    }

    /// The control: where the word fits, the button's parts read it, so the test above can see a drawn word.
    func testSplitShowsItsWordsAtTheDefaultTextSize() {
        let words = openPanes(contentSize: nil)
        XCTAssertTrue(words.contains("Split Right"), "the probe can't see Split Right's word: \(words)")
    }

    /// The texts inside the two split buttons, as XCUITest's staticTexts list them.
    private func openPanes(contentSize: UIContentSizeCategory?) -> [String] {
        AppHarness.launchSeededSimulatorTerminal(
            ["VOICEMUX_UI_TEST_TMUX_WINDOWS": #"[{"id":0,"index":0,"name":"editor","panes":[0,1]}]"#],
            contentSize: contentSize
        )
        XCTAssertTrue(AXDriver.tap("terminal.navigation.title", timeout: 10), "no window part in the title")
        XCTAssertTrue(AXDriver.tap("terminal.navigation.window.editor", timeout: 3), "no editor row")
        guard let right = AXDriver.waitForSettled("terminal.navigation.split-right", timeout: 3),
              let down = AXDriver.find("terminal.navigation.split-down") else {
            XCTFail("no split row")
            return []
        }
        AppHarness.attachScreenshot("panes-\(contentSize?.rawValue ?? "default")", to: self)
        return AXDriver.labels(inside: right) + AXDriver.labels(inside: down)
    }
}
