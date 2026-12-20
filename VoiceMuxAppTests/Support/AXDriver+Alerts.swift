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

    /// Presses the alert's `title` button, as a tap on it does: activation first; otherwise the action's own handler,
    /// a weaker path that checks only that the action is enabled (it dismisses the alert itself, so a broken
    /// dismissal can't show). Which path ran is attached to the test as "alert-handler-path".
    @discardableResult
    static func tapAlertAction(_ title: String) -> Bool {
        guard let alert = presentedAlert() else {
            XCTFail("no alert to press \(title) on")
            return false
        }
        if let button = find(title), isInside(button, alert.view), button.accessibilityActivate() {
            recordPath("\(title): activation")
            return true
        }
        guard let action = alert.actions.first(where: { $0.title == title }) else {
            XCTFail("the alert has no \(title): \(alert.actions.map { $0.title ?? "" })")
            return false
        }
        guard action.isEnabled else {
            XCTFail("the alert's \(title) is disabled")
            return false
        }
        typealias Handler = @convention(block) (UIAlertAction) -> Void
        guard let block = action.value(forKey: "handler") else {
            XCTFail("the alert's \(title) has no handler to call")
            return false
        }
        let handler = unsafeBitCast(block as AnyObject, to: Handler.self)
        recordPath("\(title): handler (activation failed)")
        alert.dismiss(animated: false) { handler(action) }
        return AppHarness.spin(timeout: 3) { presentedAlert() == nil }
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

    private static func presentedAlert() -> UIAlertController? {
        var controller = AppHarness.root?.rootViewController
        while let next = controller?.presentedViewController {
            if let alert = next as? UIAlertController { return alert }
            controller = next
        }
        return nil
    }

    private static func isInside(_ element: NSObject, _ view: UIView) -> Bool {
        let frame = element.accessibilityFrame
        return view.convert(view.bounds, to: nil).contains(CGPoint(x: frame.midX, y: frame.midY))
    }
}
