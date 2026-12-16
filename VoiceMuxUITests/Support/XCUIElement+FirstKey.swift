import XCTest

extension XCUIElement {
    /// Types `text` at the caret and checks the field grew by exactly that text, deleting what it typed and typing
    /// it again when it didn't. Since 2026-12-14 both M4 simulators lose or hold back the first synthesized key after
    /// a keyboard rises or an edit menu closes, with nothing changed on the Macs ("cho draft", "eh polish"). A held key
    /// can land seconds later, so retyping only the first key doubled it ("eecho draft"); only the whole value can be
    /// checked. The last try is kept as it landed.
    func typeTextKeepingFirstKey(_ text: String) {
        let base = typedValue
        for attempt in 1...3 {
            typeText(text)
            if waitForTypedValue(timeout: 2, { $0.count == base.count + text.count && $0.contains(text) }) { return }
            // Named in the report, so a flake says how what landed differs; lengths and an index, never the text.
            let landed = typedValue, wanted = base + text
            let differsAt = zip(landed, wanted).prefix { $0 == $1 }.count
            XCTContext.runActivity(
                named: "Try \(attempt): the field holds \(landed.count) characters, not \(wanted.count);"
                    + " differs at \(differsAt)"
            ) { _ in }
            // The last try's text stays: deleting it left the caller an empty field ("nothing was typed"), and the
            // caller's own checks say better what is wrong with what landed.
            guard attempt < 3 else { return }
            guard deleteBackToBase(base) else { return }
        }
    }

    /// Deletes back to `base`, which is how the field read before typing, and says whether it got there. A burst of
    /// deletes can lose keys like the typing before it (2026-12-16: tries of 85 and 79 characters, not 73, built on
    /// what one burst left), so after each burst the field is read again and everything past where it still agrees
    /// with `base` is deleted, up to three bursts. A field that won't go back fails the test with its length and the
    /// first differing index, rather than be typed on again.
    private func deleteBackToBase(_ base: String) -> Bool {
        for _ in 1...3 {
            let now = typedValue
            if now == base { return true }
            let kept = zip(now, base).prefix { $0 == $1 }.count
            // Short of `base` with nothing past it: deleting can't bring it back.
            guard now.count > kept else { break }
            typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: now.count - kept))
            if waitForTypedValue(timeout: 1, { $0 == base }) { return true }
        }
        let left = typedValue
        XCTFail(
            "Deleting back left \(left.count) characters, not \(base.count); differs at "
                + "\(zip(left, base).prefix { $0 == $1 }.count)"
        )
        return false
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
