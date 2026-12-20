import UIKit
import XCTest

/// Scrolling lazily built lists in process: a SwiftUI Form or List makes its rows only near the screen, so an
/// element below the fold doesn't exist until its list scrolls near it (`scrollToVisible` needs one that exists).
@MainActor
extension AXDriver {
    /// Pages the scroll view identified as `key` (Settings' `settings.form`, say) down, then back up from its top,
    /// about 0.6 of its height a step, until `reached` holds, and says whether it did.
    @discardableResult
    static func scroll(_ key: String, maxPages: Int = 30, until reached: () -> Bool) -> Bool {
        if reached() { return true }
        guard let scroll = waitFor(key, timeout: 3).flatMap(scrollView(for:)) else {
            XCTFail("no scroll view for \(key)")
            return false
        }
        for direction in [CGFloat(1), -1] {
            for _ in 0..<maxPages {
                let top = -scroll.adjustedContentInset.top
                let end = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
                let bottom = max(top, end)
                let next = min(max(scroll.contentOffset.y + direction * scroll.bounds.height * 0.6, top), bottom)
                if next == scroll.contentOffset.y { break }
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: next), animated: false)
                AppHarness.spin(timeout: 0.2)
                if reached() { return true }
            }
        }
        return reached()
    }

    /// `key`'s element once `key`'s list has scrolled near it, or nil.
    static func scroll(_ key: String, untilFinds target: String, maxPages: Int = 30) -> NSObject? {
        scroll(key, maxPages: maxPages) { find(target) != nil } ? find(target) : nil
    }

    /// The element itself when it is a scroll view, or the largest scroll view under its frame's middle.
    private static func scrollView(for element: NSObject) -> UIScrollView? {
        if let scroll = element as? UIScrollView { return scroll }
        guard let window = AppHarness.root else { return nil }
        let frame = element.accessibilityFrame
        let middle = CGPoint(x: frame.midX, y: frame.midY)
        var best: UIScrollView?
        func walk(_ view: UIView) {
            if let scroll = view as? UIScrollView, scroll.isScrollEnabled,
               scroll.convert(scroll.bounds, to: nil).contains(middle),
               scroll.bounds.height * scroll.bounds.width > (best.map { $0.bounds.height * $0.bounds.width } ?? 0) {
                best = scroll
            }
            view.subviews.forEach(walk)
        }
        walk(window)
        return best
    }
}
