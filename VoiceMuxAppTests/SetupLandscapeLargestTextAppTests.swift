import UIKit
import XCTest
@testable import VoiceMux

/// On its side at the largest text size, the setup wizard's buttons stand beside the page rather than under it, so
/// its text scrolls in the screen's whole height instead of a strip between the bar and the buttons.
/// (SetupLandscapeLargestTextUITests, moved in process: the app turned by `AppHarness.rotate(to:)`.)
@MainActor
final class SetupLandscapeLargestTextAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testWelcomeAndAStepScrollBesideTheirButtons() {
        AppHarness.launch(["VOICEMUX_UI_TEST_SETUP": "firstLaunch"], contentSize: .accessibilityExtraExtraExtraLarge)
        XCTAssertNotNil(AXDriver.waitForSettled("setup.page.welcome", timeout: 10), "no Welcome")
        let primary = AXDriver.waitForSettled("setup.primary", timeout: 5)
        XCTAssertNotNil(primary, "no primary button")
        XCTAssertTrue(primary?.accessibilityTraits.contains(.button) ?? false, "setup.primary isn't a button")
        // The UI test's XCUIDevice .landscapeLeft is the device's turn: the interface's .landscapeRight.
        XCTAssertTrue(AppHarness.rotate(to: .landscapeRight))
        assertRoom(for: "setup.page.welcome", tag: "welcome")

        XCTAssertTrue(TouchDriver.tap("setup.primary"), "no primary button to tap")
        XCTAssertNotNil(AXDriver.waitForSettled("setup.page.server.connect", timeout: 5), "no server step")
        AppHarness.waitForTransitions()
        assertRoom(for: "setup.page.server.connect", tag: "server")
    }

    // MARK: Helpers

    private func assertRoom(for page: String, tag: String, file: StaticString = #filePath, line: UInt = #line) {
        AppHarness.attachScreenshot("setup-landscape-\(tag)", to: self)
        guard let window = AppHarness.root, let element = AXDriver.find(page),
              let primary = AXDriver.find("setup.primary") else {
            return XCTFail("\(tag): no page or no primary button", file: file, line: line)
        }
        // Welcome's page is in the wizard's scroll view; the server step's page is a form, which scrolls itself.
        let pageFrame = window.convert(element.accessibilityFrame, from: nil)
        guard let room = scrollFrame(meeting: pageFrame, in: window) else {
            return XCTFail("\(tag): the page doesn't scroll", file: file, line: line)
        }
        // The landscape screen is 402 points high; under its bar about 300 are the page's to use.
        XCTAssertGreaterThanOrEqual(room.height, 200, "\(tag): the page has a strip of \(room)", file: file, line: line)
        let primaryFrame = window.convert(primary.accessibilityFrame, from: nil)
        XCTAssertFalse(room.intersects(primaryFrame), "\(tag): the page at \(room) runs under \(primaryFrame)",
                       file: file, line: line)
    }

    /// The shown frame, in the window, of the scroll view that holds most of `pageFrame`: the page's own (a form's
    /// collection view) or the one it lies in. Text views, which scroll too, are left out.
    private func scrollFrame(meeting pageFrame: CGRect, in window: UIWindow) -> CGRect? {
        var best: (frame: CGRect, area: CGFloat)?
        func walk(_ view: UIView) {
            guard !view.isHidden, view.alpha > 0 else { return }
            if let scroll = view as? UIScrollView, !(scroll is UITextView), scroll.isScrollEnabled {
                let frame = scroll.convert(scroll.bounds, to: window).intersection(window.bounds)
                let shared = frame.intersection(pageFrame)
                let area = shared.isNull ? 0 : shared.width * shared.height
                if area > (best?.area ?? 0) { best = (frame, area) }
            }
            view.subviews.forEach(walk)
        }
        walk(window)
        return best?.frame
    }
}
