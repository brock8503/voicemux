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

    /// The first shown element whose identifier, or else label, is `key`: in the app's window, then in the app's
    /// other windows (the toast's).
    static func find(_ key: String) -> NSObject? {
        first { node in
            identifier(of: node) == key || (node.isAccessibilityElement && node.accessibilityLabel == key)
        }
    }

    /// The first element whose identifier `matches`, as a predicate query on XCUITest's identifiers does
    /// (`agent.highlight.window.` prefixes, say).
    static func find(where matches: (String) -> Bool) -> NSObject? {
        first { node in identifier(of: node).map(matches) ?? false }
    }

    /// Every element whose identifier `matches`, in the order `find` meets them.
    static func findAll(where matches: (String) -> Bool) -> [NSObject] {
        var found: [NSObject] = []
        var seen = Set<ObjectIdentifier>()
        for window in windows {
            walk(window, &seen) { node in
                if identifier(of: node).map(matches) ?? false { found.append(node) }
                return false
            }
        }
        return found
    }

    /// Every accessibility element whose label `matches` ("Done", or a "Reorder" handle's prefix), in `find`'s order.
    static func findAllByLabel(_ matches: (String) -> Bool) -> [NSObject] {
        var found: [NSObject] = []
        var seen = Set<ObjectIdentifier>()
        for window in windows {
            walk(window, &seen) { node in
                if node.isAccessibilityElement, node.accessibilityLabel.map(matches) ?? false { found.append(node) }
                return false
            }
        }
        return found
    }

    private static func first(_ test: (NSObject) -> Bool) -> NSObject? {
        var seen = Set<ObjectIdentifier>()
        for window in windows {
            if let hit = walk(window, &seen, stopAt: test) { return hit }
        }
        return nil
    }

    /// The harness's window first, then the scene's other shown windows, the keyboard's left out.
    private static var windows: [UIWindow] {
        guard let root = AppHarness.root else { return [] }
        let others = root.windowScene?.windows.filter {
            $0 !== root && !$0.isHidden && !String(describing: Swift.type(of: $0)).contains("Keyboard")
        } ?? []
        return [root] + others
    }

    /// Walks the shown views and elements under `node` once each, returning the first `stopAt` accepts.
    @discardableResult
    private static func walk(
        _ node: NSObject, _ seen: inout Set<ObjectIdentifier>, stopAt: (NSObject) -> Bool
    ) -> NSObject? {
        guard seen.insert(ObjectIdentifier(node)).inserted else { return nil }
        if let view = node as? UIView, view.isHidden || view.alpha == 0 { return nil }
        if stopAt(node) { return node }
        for child in children(of: node) {
            if let hit = walk(child, &seen, stopAt: stopAt) { return hit }
        }
        return nil
    }

    /// The shown elements, one a line, indented by depth: type, identifier, label and frame, for a failure's
    /// record of what the screen held.
    static func treeDescription() -> String {
        var lines: [String] = []
        var seen = Set<ObjectIdentifier>()
        func describe(_ node: NSObject, _ depth: Int) {
            guard seen.insert(ObjectIdentifier(node)).inserted else { return }
            if let view = node as? UIView, view.isHidden || view.alpha == 0 { return }
            let id = identifier(of: node).flatMap { $0.isEmpty ? nil : " id=\($0)" } ?? ""
            let label = node.accessibilityLabel.flatMap { $0.isEmpty ? nil : " label=\"\($0)\"" } ?? ""
            if !id.isEmpty || !label.isEmpty || node is UIWindow {
                let frame = node.accessibilityFrame.integral
                lines.append(String(repeating: "  ", count: depth) + "\(Swift.type(of: node))\(id)\(label) \(frame)")
            }
            for child in children(of: node) { describe(child, depth + 1) }
        }
        for window in windows { describe(window, 0) }
        return lines.joined(separator: "\n")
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
        // SwiftUI keeps a combined element's parts (a button's texts) as its automation elements, which XCUITest
        // lists as the element's children.
        if result.isEmpty, let parts = node.automationElements as? [NSObject] { result += parts }
        if let view = node as? UIView { result += view.subviews }
        return result
    }

    /// The labels of the elements inside `element`, as XCUITest's `staticTexts` of an element lists them.
    static func labels(inside element: NSObject) -> [String] {
        elements(inside: element).compactMap(\.accessibilityLabel)
    }

    /// The labelled elements inside `element`, in the order `labels(inside:)` reads them: an element's own texts,
    /// as XCUITest's `staticTexts` of it are, never a neighbour that overlaps it.
    static func elements(inside element: NSObject) -> [NSObject] {
        var result: [NSObject] = []
        var seen = Set<ObjectIdentifier>()
        func walk(_ node: NSObject) {
            guard seen.insert(ObjectIdentifier(node)).inserted else { return }
            if node !== element, node.isAccessibilityElement, node.accessibilityLabel != nil {
                result.append(node)
            }
            children(of: node).forEach(walk)
        }
        walk(element)
        return result
    }

    /// The text input behind `key`'s field: the element itself for a UIKit field, else the one its frame covers.
    static func textInput(_ key: String) -> (UIView & UITextInput)? {
        guard let element = find(key) else { return nil }
        if let field = element as? UIView & UITextInput { return field }
        let frame = element.accessibilityFrame
        var found: (UIView & UITextInput)?
        func walk(_ view: UIView) {
            if found == nil, let input = view as? UIView & UITextInput,
               view.convert(view.bounds, to: nil).intersects(frame) {
                found = input
            }
            view.subviews.forEach(walk)
        }
        windows.forEach(walk)
        return found
    }

    /// Gives `key`'s field the focus and waits for it to hold, as a tap does: a form that moves its own focus as it
    /// opens takes it back.
    @discardableResult
    static func focus(_ key: String) -> (UIView & UITextInput)? {
        guard let input = textInput(key) ?? textInputAfterATap(key) else {
            XCTFail("no text input for \(key)")
            return nil
        }
        let focused = AppHarness.spin(timeout: 3) {
            if !input.isFirstResponder { input.becomeFirstResponder() }
            AppHarness.spin(timeout: 0.1)
            return input.isFirstResponder
        }
        guard focused else {
            XCTFail("\(key) never took the focus")
            return nil
        }
        return input
    }

    /// Focuses `key`'s field and types `text` at its end, as the keyboard does; "\n" is Return. Empty text is
    /// refused: the keyboard never inserts it, and SwiftUI's field stops taking its binding's changes after it.
    static func type(_ text: String, into key: String) {
        precondition(!text.isEmpty, "use focus(_:) to focus a field without typing")
        guard let input = focus(key) else { return }
        input.selectedTextRange = input.textRange(from: input.endOfDocument, to: input.endOfDocument)
        input.insertText(text)
        AppHarness.spin(timeout: 0.1)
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
        if element.accessibilityActivate() { return true }
        if let control = segmentedControl(holding: element), let label = element.accessibilityLabel,
           let index = (0..<control.numberOfSegments).first(where: { control.titleForSegment(at: $0) == label }) {
            // A segment doesn't answer activation; a tap on it selects it and tells the control's targets.
            control.selectedSegmentIndex = index
            control.sendActions(for: .valueChanged)
            return true
        }
        XCTFail("\(key) didn't activate (\(Swift.type(of: element)))")
        return false
    }

    /// `key`'s element once its frame has held still for two looks 0.1 s apart: an element that is still sliding
    /// in has the frame of part of its way. XCUITest waits for the app to go idle before it reads a frame.
    static func waitForSettled(_ key: String, timeout: TimeInterval) -> NSObject? {
        var last = CGRect.null
        var found: NSObject?
        AppHarness.spin(timeout: timeout) {
            found = find(key)
            guard let frame = found?.accessibilityFrame else { return false }
            defer { last = frame }
            if frame == last { return true }
            AppHarness.spin(timeout: 0.1)
            return false
        }
        return found
    }

    private static func segmentedControl(holding element: NSObject) -> UISegmentedControl? {
        var view = (element as? UIView)?.superview
        while let current = view {
            if let control = current as? UISegmentedControl { return control }
            view = current.superview
        }
        return nil
    }

    /// Whether `element` is enabled. A toolbar button's identifier is on its bar item host, which never says it is
    /// disabled: the button node inside it does.
    static func isEnabled(_ element: NSObject) -> Bool {
        !element.accessibilityTraits.contains(.notEnabled)
            && !children(of: element).contains { $0.accessibilityTraits.contains(.notEnabled) }
    }

    /// Scrolls the scroll views that hold `element` until it is whole on screen, as a swipe would.
    static func scrollToVisible(_ element: NSObject) {
        guard let window = AppHarness.root else { return }
        for scroll in scrollViews(in: window) {
            let inScroll = scroll.convert(element.accessibilityFrame, from: nil)
            // Only a scroll view whose content holds the element.
            guard CGRect(origin: .zero, size: scroll.contentSize).intersects(inScroll) else { continue }
            scroll.scrollRectToVisible(inScroll.insetBy(dx: 0, dy: -8), animated: false)
        }
        AppHarness.spin(timeout: 0.2)
    }

    private static func scrollViews(in view: UIView) -> [UIScrollView] {
        var found = view.subviews.flatMap { scrollViews(in: $0) }
        if let scroll = view as? UIScrollView, scroll.isScrollEnabled { found.insert(scroll, at: 0) }
        return found
    }

    /// Whether a touch at `element`'s activation point reaches it, as XCUITest's isHittable asks: it is shown, its
    /// point is on screen, and accessibility's hit test there finds it or something inside it, not a view over it.
    static func isHittable(_ element: NSObject) -> Bool {
        guard let window = AppHarness.root, !element.accessibilityElementsHidden else { return false }
        let point = element.accessibilityActivationPoint
        guard window.bounds.contains(window.convert(point, from: nil)) else { return false }
        for candidate in AppHarness.touchableWindows {
            guard let hit = candidate.accessibilityHitTest(candidate.convert(point, from: nil), event: nil) as? NSObject
            else { continue }
            return isSelfOrInside(hit, element)
        }
        return false
    }

    /// Whether `object` is `element` or lies inside it, in the view tree or the accessibility tree.
    private static func isSelfOrInside(_ object: NSObject, _ element: NSObject) -> Bool {
        if object === element { return true }
        if let view = object as? UIView, let owner = element as? UIView, view.isDescendant(of: owner) { return true }
        return children(of: element).contains { isSelfOrInside(object, $0) }
    }
}
