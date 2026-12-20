import UIKit
import XCTest

/// Alerts in process: SwiftUI's `.alert` presents a UIAlertController over the root window's view controllers.
@MainActor
extension AXDriver {
    /// The alert on screen, waiting up to `timeout` for one.
    static func alert(timeout: TimeInterval) -> UIAlertController? {
        var found: UIAlertController?
        AppHarness.spin(timeout: timeout) { found = presentedAlert(); return found != nil }
        return found ?? presentedAlert()
    }

    /// Presses the alert's `title` button with a real touch, once it has settled (the alert animates in), and waits for
    /// the alert to go. Accessibility's activation doesn't press SwiftUI alert buttons in process.
    @discardableResult
    static func tapAlertAction(_ title: String) -> Bool {
        guard let alert = presentedAlert() else {
            XCTFail("no alert to press \(title) on")
            return false
        }
        // The button inside the alert, not a control behind it with the same name, once its frame holds still.
        var last = CGRect.null
        var frame = CGRect.null
        let settled = AppHarness.spin(timeout: 3) {
            frame = button(title, in: alert.view)?.accessibilityFrame ?? .null
            defer { last = frame }
            return !frame.isNull && frame == last
        }
        guard settled else {
            XCTFail("the alert has no \(title) to touch")
            return false
        }
        TouchDriver.tap(at: CGPoint(x: frame.midX, y: frame.midY))
        recordPath("\(title): touch")
        let gone = AppHarness.spin(timeout: 3) { presentedAlert() == nil }
        if !gone { XCTFail("the alert stayed after the touch on \(title)") }
        return gone
    }

    /// Kept with the test's results, so a run shows which way the alert was pressed.
    private static func recordPath(_ path: String) {
        XCTContext.runActivity(named: "alert-handler-path") { activity in
            let attachment = XCTAttachment(string: path)
            attachment.name = "alert-handler-path"
            attachment.lifetime = .keepAlways
            activity.add(attachment)
        }
    }

    /// The accessibility element labelled `title` under `view`.
    private static func button(_ title: String, in view: UIView) -> NSObject? {
        if view.isAccessibilityElement, view.accessibilityLabel == title { return view }
        for element in (view.accessibilityElements as? [NSObject]) ?? [] where element.accessibilityLabel == title {
            return element
        }
        for subview in view.subviews {
            if let hit = button(title, in: subview) { return hit }
        }
        return nil
    }

    private static func presentedAlert() -> UIAlertController? {
        var controller = AppHarness.root?.rootViewController
        while let next = controller?.presentedViewController {
            if let alert = next as? UIAlertController { return alert }
            controller = next
        }
        return nil
    }

}
