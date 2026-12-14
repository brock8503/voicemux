import XCTest

extension XCUIElement {
    /// Types `text` at the caret and checks the field grew by exactly that text, deleting what it typed and typing
    /// it again when it didn't. Since 2026-12-14 both M4 simulators lose or hold back the first synthesized key after
    /// a keyboard rises or an edit menu closes, with nothing changed on the Macs ("cho draft", "eh polish"). A held key
    /// can land seconds later, so retyping only the first key doubled it ("eecho draft"); only the whole value can be
    /// checked.
    func typeTextKeepingFirstKey(_ text: String) {
        let base = typedValue
        for _ in 0..<3 {
            typeText(text)
            if waitForTypedValue(timeout: 2, { $0.count == base.count + text.count && $0.contains(text) }) { return }
            let added = max(0, typedValue.count - base.count)
            typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: added))
            _ = waitForTypedValue(timeout: 1) { $0 == base }
        }
    }

    /// The field's text, empty while it only shows its placeholder.
    var typedValue: String {
        let text = value as? String ?? ""
        return text == placeholderValue ? "" : text
    }

    /// Waits until the field's text passes `isDone`, checking every tenth of a second.
    func waitForTypedValue(timeout: TimeInterval, _ isDone: (String) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !isDone(typedValue) {
            guard Date() < deadline else { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return true
    }
}
