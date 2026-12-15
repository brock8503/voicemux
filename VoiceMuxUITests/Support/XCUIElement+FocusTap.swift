import XCTest

extension XCUIElement {
    /// Taps a text field until it holds the keyboard, failing the test if three taps don't move it there. On iOS 18 a
    /// tap that lands while the keyboard is still rising can leave the keyboard on the field before, and the next
    /// typeText then fails with "Neither element nor any descendant has keyboard focus".
    func tapUntilKeyboardFocused(file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<3 {
            tap()
            if waitForKeyboardFocus(timeout: 1.5) { return }
        }
        XCTFail("\(self) never took the keyboard", file: file, line: line)
    }

    /// Checks for the keyboard every tenth of a second: an XCTNSPredicateExpectation polls only about once a second,
    /// so with a short timeout it looks once, right after the tap, before focus has moved.
    private func waitForKeyboardFocus(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while (value(forKey: "hasKeyboardFocus") as? Bool) != true {
            guard Date() < deadline else { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return true
    }
}
