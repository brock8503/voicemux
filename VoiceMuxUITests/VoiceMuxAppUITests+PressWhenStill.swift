import XCTest

extension VoiceMuxAppUITests {
    /// Long-presses the composer's `field` once it holds still. The tap that focused it raised the keyboard, and the
    /// composer rides up with it: a press that starts while the field moves opens no edit menu on iOS 18, so Paste
    /// never shows.
    func pressWhenStill(_ field: XCUIElement) {
        XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 3), "No keyboard came up for the field.")
        XCTAssertTrue(field.waitToSettle(), "The field kept moving with the keyboard.")
        field.press(forDuration: 1.0)
    }
}
