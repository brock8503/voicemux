import UIKit
import XCTest

/// Navigation bars by title, and the growing field that wants a tap before it takes typing.
extension AXDriver {
    /// The navigation bar titled `title` (UIKit names a bar after its title), waiting up to `timeout` for it.
    static func navigationBar(_ title: String, timeout: TimeInterval = 0) -> UINavigationBar? {
        var bar: UINavigationBar?
        AppHarness.spin(timeout: timeout) {
            bar = findAll { $0 == title }.lazy.compactMap { $0 as? UINavigationBar }.first
            return bar != nil
        }
        return bar ?? findAll { $0 == title }.lazy.compactMap { $0 as? UINavigationBar }.first
    }

    /// Whether the bar titled `title` holds an element labelled `label` (a toolbar plus, say). The bar must be on
    /// screen: a missing bar fails, so "no plus" can't pass for want of the bar.
    static func navigationBar(
        _ title: String, has label: String, file: StaticString = #filePath, line: UInt = #line
    ) -> Bool {
        guard let bar = navigationBar(title) else {
            XCTFail("no \(title) bar to look in for \(label)", file: file, line: line)
            return false
        }
        return labels(inside: bar).contains(label)
    }

    /// SwiftUI's growing field (VerticalTextView) shows a placeholder until it is tapped, and only then makes the
    /// text view that takes the typing: activation, then a touch, as a finger's tap would.
    static func textInputAfterATap(_ key: String) -> (UIView & UITextInput)? {
        guard let element = waitForSettled(key, timeout: 2) else { return nil }
        var input: (UIView & UITextInput)?
        if element.accessibilityActivate() {
            AppHarness.spin(timeout: 1) { input = textInput(key); return input != nil }
            if let input { return input }
        }
        let frame = element.accessibilityFrame
        TouchDriver.tap(at: CGPoint(x: frame.midX, y: frame.midY))
        AppHarness.spin(timeout: 1) { input = textInput(key); return input != nil }
        return input
    }
}
