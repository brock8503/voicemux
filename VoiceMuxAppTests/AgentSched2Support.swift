import UIKit
import XCTest
@testable import VoiceMux

/// Touch and keyboard steps for the drawer composer and Settings autosave tests.
@MainActor
enum Sched2 {
    // MARK: Agent bar and drawer

    /// Starts a text conversation from the agent's bar, by a touch, and waits for it to go live, as the UI tests'
    /// `startAgentDocked`.
    static func startDocked(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNotNil(AXDriver.waitForSettled("agent.dock", timeout: 5), "no agent bar", file: file, line: line)
        XCTAssertTrue(TouchDriver.tap("agent.dock"), file: file, line: line)
        XCTAssertTrue(
            AXDriver.waitForAbsence("agent.dock.placeholder", timeout: 3), "the conversation never started",
            file: file, line: line
        )
    }

    /// Starts docked and touches the bar to expand it into the drawer, as `openAgentDrawer`.
    static func openDrawer(file: StaticString = #filePath, line: UInt = #line) {
        startDocked(file: file, line: line)
        XCTAssertTrue(TouchDriver.tap("agent.dock"), file: file, line: line)
        XCTAssertNotNil(AXDriver.waitFor("agent.drawer", timeout: 3), "no drawer", file: file, line: line)
        AppHarness.waitForTransitions()
    }

    /// `key`'s element, failing unless it is a button, as XCUITest's `app.buttons[key]`.
    @discardableResult
    static func button(
        _ key: String, timeout: TimeInterval = 3, file: StaticString = #filePath, line: UInt = #line
    ) -> NSObject? {
        guard let element = AXDriver.waitFor(key, timeout: timeout) else {
            XCTFail("no \(key)", file: file, line: line)
            return nil
        }
        XCTAssertTrue(isButton(element), "\(key) isn't a button: \(element)", file: file, line: line)
        return element
    }

    /// Whether `element`, or the node SwiftUI keeps inside a toolbar host, says it is a button.
    static func isButton(_ element: NSObject) -> Bool {
        if element.accessibilityTraits.contains(.button) { return true }
        let parts = (element.accessibilityElements as? [NSObject]) ?? (element.automationElements as? [NSObject]) ?? []
        return parts.contains { $0.accessibilityTraits.contains(.button) }
    }

    /// The text view behind `key` (the composers' growing fields), failing unless it is one, as XCUITest's
    /// `app.textViews[key]`.
    static func textView(
        _ key: String, timeout: TimeInterval = 3, file: StaticString = #filePath, line: UInt = #line
    ) -> UITextView? {
        guard AXDriver.waitFor(key, timeout: timeout) != nil else {
            XCTFail("no \(key)", file: file, line: line)
            return nil
        }
        guard let view = AXDriver.textInput(key) as? UITextView else {
            XCTFail("\(key) isn't a text view: \(String(describing: AXDriver.textInput(key)))", file: file, line: line)
            return nil
        }
        return view
    }

    /// The text field behind `key`, failing unless it is one, as XCUITest's `app.textFields[key]`.
    static func textField(_ key: String, file: StaticString = #filePath, line: UInt = #line) -> UITextField? {
        guard let field = AXDriver.textInput(key) as? UITextField else {
            XCTFail("\(key) isn't a text field: \(String(describing: AXDriver.textInput(key)))", file: file, line: line)
            return nil
        }
        return field
    }

    /// Touches the centre of `key`'s field and waits for it to take the keyboard.
    @discardableResult
    static func tapToFocus(
        _ key: String, timeout: TimeInterval = 3, file: StaticString = #filePath, line: UInt = #line
    ) -> Bool {
        XCTAssertTrue(TouchDriver.tap(key), file: file, line: line)
        let focused = AppHarness.spin(timeout: timeout) { AXDriver.textInput(key)?.isFirstResponder == true }
        XCTAssertTrue(focused, "the touch on \(key) didn't give it the keyboard", file: file, line: line)
        return focused
    }

    /// Whether `key`'s field holds the keyboard, as XCUITest's `hasKeyboardFocus`.
    static func hasKeyboardFocus(_ key: String) -> Bool {
        AXDriver.textInput(key)?.isFirstResponder == true
    }

    static func waitForKeyboardFocus(_ key: String, _ focused: Bool, timeout: TimeInterval = 3) -> Bool {
        AppHarness.spin(timeout: timeout) { hasKeyboardFocus(key) == focused }
    }

    // MARK: The terminal's keyboard

    /// The terminal keyboard marker's value: `owner=…;firstResponder=…;…`.
    static var continuity: String {
        AXDriver.find("terminal.keyboard.continuity")?.accessibilityValue ?? ""
    }

    static func waitForTerminalFirstResponder(_ expected: Bool, timeout: TimeInterval = 5) -> Bool {
        AppHarness.spin(timeout: timeout) { continuity.contains("firstResponder=\(expected);") }
    }

    // MARK: The software keyboard

    private static var tokens: [NSObjectProtocol] = []
    private static var keyboardFrame: CGRect?

    /// Listens for the software keyboard; call before launching.
    static func watchKeyboard() {
        keyboardFrame = nil
        guard tokens.isEmpty else { return }
        let center = NotificationCenter.default
        tokens.append(center.addObserver(
            forName: UIResponder.keyboardDidShowNotification, object: nil, queue: .main
        ) { note in
            let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
            MainActor.assumeIsolated { keyboardFrame = frame }
        })
        tokens.append(center.addObserver(
            forName: UIResponder.keyboardDidHideNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { keyboardFrame = nil }
        })
    }

    /// Waits for the software keyboard to be up, as XCUITest's `app.keyboards.firstMatch` existing: taller than
    /// the hardware keyboard's bar.
    static func waitForKeyboard(timeout: TimeInterval = 5) -> Bool {
        AppHarness.spin(timeout: timeout) { (keyboardFrame?.height ?? 0) > 100 }
    }

    /// Types `text` through the keyboard's own input, a character at a time, as KIF's typist does
    /// (`UIKeyboardImpl addInputString:`): what a key press sends, so Return goes through the field's own return
    /// handling, as the on-screen key's does. Needs the software keyboard up for the focused field: on a simulator
    /// with a hardware keyboard attached there is none, and typing fails.
    static func typeKeys(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        guard waitForKeyboard() else {
            return XCTFail("no software keyboard to type \(text.debugDescription) on", file: file, line: line)
        }
        let impl = (NSClassFromString("UIKeyboardImpl") as AnyObject?)?
            .perform(NSSelectorFromString("activeInstance"))?.takeUnretainedValue() as? NSObject
        let add = NSSelectorFromString("addInputString:")
        guard let impl, impl.responds(to: add) else {
            return XCTFail("the keyboard has no input to type into", file: file, line: line)
        }
        for character in text {
            impl.perform(add, with: String(character))
            AppHarness.spin(timeout: 0.05)
        }
        AppHarness.spin(timeout: 0.2)
    }

    /// Whether any element named `key` carries `trait`: a bar item's host has none, the node inside it has them.
    static func hasTrait(_ key: String, _ trait: UIAccessibilityTraits) -> Bool {
        AXDriver.findAll { $0 == key }.contains { $0.accessibilityTraits.contains(trait) }
    }

    // MARK: Settings

    /// Home's Settings, by a touch on its toolbar button.
    static func openSettingsFromHome(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNotNil(
            AXDriver.waitForSettled("library.settings", timeout: 20), "no Settings", file: file, line: line
        )
        XCTAssertTrue(hasTrait("library.settings", .button), "Settings isn't a button", file: file, line: line)
        XCTAssertTrue(TouchDriver.tap("library.settings"), file: file, line: line)
        XCTAssertNotNil(AXDriver.waitFor("settings.form", timeout: 20), "Settings didn't open", file: file, line: line)
        AppHarness.waitForTransitions()
    }

    /// Home's Settings is pushed: a touch on its Back, labelled Home, closes it.
    static func closeSettingsToHome(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(TouchDriver.tap("Home"), "no way back to Home", file: file, line: line)
        XCTAssertNotNil(
            AXDriver.waitForSettled("library.settings", timeout: 5), "Settings didn't close", file: file, line: line
        )
        XCTAssertTrue(hasTrait("library.settings", .button), "Settings isn't a button", file: file, line: line)
    }

    /// Page the form to a fully visible, hittable row. The form's accessibility node isn't always the
    /// scroll view; AXDriver resolves the backing view so it can reverse direction at the bottom.
    static func reachInSettings(_ key: String, file: StaticString = #filePath, line: UInt = #line) {
        let reached = AXDriver.scroll("settings.form") { shownInSettings(key) != nil }
        XCTAssertTrue(reached, "\(key) isn't on screen", file: file, line: line)
    }

    private static func shownInSettings(_ key: String) -> NSObject? {
        guard let window = AppHarness.root, let row = AXDriver.find(key) else { return nil }
        let frame = row.accessibilityFrame
        guard frame.minY >= window.safeAreaInsets.top + 44, frame.maxY <= window.bounds.maxY - 34 else { return nil }
        return AXDriver.isHittable(row) ? row : nil
    }

    /// One drag of Settings' form, from its leading edge: up shows the rows below.
    static func dragSettings(upward: Bool) {
        guard let window = AppHarness.root else { return }
        let bounds = window.bounds
        let low = CGPoint(x: bounds.minX + 12, y: bounds.maxY * 0.8)
        let high = CGPoint(x: bounds.minX + 12, y: bounds.maxY * 0.3)
        TouchDriver.drag(from: upward ? low : high, to: upward ? high : low)
        AppHarness.spin(timeout: 0.3)
    }

    /// The switch row `key`'s value, "0" or "1", failing on a row that isn't a switch.
    static func switchValue(_ key: String, file: StaticString = #filePath, line: UInt = #line) -> String? {
        let isSwitch = AXDriver.findAll { $0 == key }.contains { $0 is UISwitch } || hasTrait(key, .toggleButton)
        XCTAssertTrue(isSwitch, "\(key) isn't a switch", file: file, line: line)
        let value = AXDriver.find(key)?.accessibilityValue
        XCTAssertTrue(
            ["0", "1"].contains(value ?? ""), "\(key) isn't a switch: \(value ?? "nil")", file: file, line: line
        )
        return value
    }

    /// Touches the switch at the trailing end of `key`'s row, as the UI tests' tap at 0.93 of its width.
    static func flipSwitch(_ key: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let row = AXDriver.waitForSettled(key, timeout: 3) else {
            return XCTFail("no \(key) to flip", file: file, line: line)
        }
        let frame = row.accessibilityFrame
        TouchDriver.tap(at: CGPoint(x: frame.minX + frame.width * 0.93, y: frame.midY))
    }
}
