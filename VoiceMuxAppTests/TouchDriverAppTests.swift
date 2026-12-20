import UIKit
import XCTest
@testable import VoiceMux

/// Synthesized touches reach the app as a finger's do: a tap opens Settings from Home's toolbar, which
/// accessibility's activation can't, and a drag scrolls the Settings form.
@MainActor
final class TouchDriverAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testATapOpensSettingsAndADragScrollsIt() {
        AppHarness.launch(AppHarness.seededServerEnvironment)
        XCTAssertTrue(TouchDriver.tap("library.settings"))
        guard let form = AXDriver.waitFor("settings.form", timeout: 5) else {
            return XCTFail("the tap didn't open Settings")
        }
        guard let scroll = form as? UIScrollView ?? (form as? UIView)?.firstSuperview(of: UIScrollView.self) else {
            return XCTFail("Settings isn't a scroll view: \(Swift.type(of: form))")
        }
        AppHarness.spin(timeout: 0.5)
        let before = scroll.contentOffset.y
        let frame = scroll.convert(scroll.bounds, to: nil)
        TouchDriver.drag(
            from: CGPoint(x: frame.midX, y: frame.maxY - 120), to: CGPoint(x: frame.midX, y: frame.minY + 160)
        )
        let scrolled = AppHarness.spin(timeout: 2) { scroll.contentOffset.y > before + 100 }
        XCTAssertTrue(scrolled, "the drag didn't scroll Settings: \(before) to \(scroll.contentOffset.y)")
    }
}

private extension UIView {
    func firstSuperview<T: UIView>(of type: T.Type) -> T? {
        var view = superview
        while let current = view {
            if let match = current as? T { return match }
            view = current.superview
        }
        return nil
    }
}
