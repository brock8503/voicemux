import UIKit
import XCTest

/// Finds the app's elements by walking its accessibility tree in process, by identifier or else label, and taps
/// them with accessibilityActivate: no XCUI and no synthesized touches.
@MainActor
enum AXDriver {
    /// SwiftUI builds its accessibility tree only once something asks for one (`AccessibilityEnabler`).
    static func enableAccessibility() {
        guard !isEnabled else { return }
        isEnabled = AccessibilityEnabler.enable()
        XCTAssertTrue(isEnabled, "accessibility didn't come on: the driver will find nothing")
    }

    private static var isEnabled = false

    /// The first shown element whose identifier, or else label, is `key`.
    static func find(_ key: String) -> NSObject? {
        guard let window = AppHarness.root else { return nil }
        var seen = Set<ObjectIdentifier>()
        return search(window, key, &seen)
    }

    private static func search(_ node: NSObject, _ key: String, _ seen: inout Set<ObjectIdentifier>) -> NSObject? {
        guard seen.insert(ObjectIdentifier(node)).inserted else { return nil }
        if let view = node as? UIView, view.isHidden || view.alpha == 0 { return nil }
        if identifier(of: node) == key { return node }
        if node.isAccessibilityElement, node.accessibilityLabel == key { return node }
        for child in children(of: node) {
            if let hit = search(child, key, &seen) { return hit }
        }
        return nil
    }

    /// SwiftUI's elements answer accessibilityIdentifier without declaring UIAccessibilityIdentification.
    private static func identifier(of node: NSObject) -> String? {
        let selector = NSSelectorFromString("accessibilityIdentifier")
        guard node.responds(to: selector) else { return nil }
        return node.perform(selector)?.takeUnretainedValue() as? String
    }

    private static func children(of node: NSObject) -> [NSObject] {
        var result: [NSObject] = []
        if let elements = node.accessibilityElements as? [NSObject] {
            result += elements
        } else {
            let count = node.accessibilityElementCount()
            if count != NSNotFound, count > 0 {
                for index in 0..<count {
                    if let element = node.accessibilityElement(at: index) as? NSObject { result.append(element) }
                }
            }
        }
        if let view = node as? UIView { result += view.subviews }
        return result
    }

    static func waitFor(_ key: String, timeout: TimeInterval) -> NSObject? {
        var found: NSObject?
        AppHarness.spin(timeout: timeout) { found = find(key); return found != nil }
        return found
    }

    static func waitForAbsence(_ key: String, timeout: TimeInterval) -> Bool {
        AppHarness.spin(timeout: timeout) { find(key) == nil }
    }

    /// Activates `key`'s element, as VoiceOver's double tap does. SwiftUI toolbar buttons don't answer it.
    @discardableResult
    static func tap(_ key: String, timeout: TimeInterval = 5) -> Bool {
        guard let element = waitFor(key, timeout: timeout) else {
            XCTFail("no \(key) to tap")
            return false
        }
        let activated = element.accessibilityActivate()
        XCTAssertTrue(activated, "\(key) didn't activate")
        return activated
    }

    static func isEnabled(_ element: NSObject) -> Bool {
        !element.accessibilityTraits.contains(.notEnabled)
    }
}
