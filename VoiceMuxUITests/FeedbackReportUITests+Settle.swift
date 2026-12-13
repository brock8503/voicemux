import XCTest

@MainActor
extension FeedbackReportUITests {
    /// Taps a field and waits for the keyboard to finish coming up: a key typed while it is still sliding in is
    /// lost, even with the field focused.
    func tapForKeyboard(_ field: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        field.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitToExist(timeout: 5), "no keyboard", file: file, line: line)
        XCTAssertTrue(waitToSettle(keyboard), "the keyboard never stopped moving", file: file, line: line)
    }

    /// Taps `button` once `sheet` has stopped moving. A sheet exists as soon as it starts sliding in, and a tap
    /// before it has arrived is lost.
    func tapOnceSettled(
        _ button: XCUIElement, in sheet: XCUIElement, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertTrue(waitToSettle(sheet), "the sheet never stopped moving", file: file, line: line)
        button.tap()
    }

    /// Waits until the element exists and its frame holds still for a tenth of a second. A missing element's frame
    /// reads as zero each time, which would pass for settled.
    func waitToSettle(_ element: XCUIElement, timeout: TimeInterval = 3) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        guard element.waitToExist(timeout: timeout) else { return false }
        var last = element.frame
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            let frame = element.frame
            if frame == last { return true }
            last = frame
        }
        return false
    }
}
