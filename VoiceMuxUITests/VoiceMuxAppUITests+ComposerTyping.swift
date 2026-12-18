import XCTest

extension VoiceMuxAppUITests {
    /// Types `text` into an empty composer that just took the keyboard.
    ///
    /// The composer is first responder, and the keyboard on screen, before iOS's keyboard has moved its typing to
    /// it, and a key sent in that gap is dropped: on the M4s the first key was lost 3 of 10 times ("xplain why
    /// this composer keeps its width", "eep this draft"). Nothing in the app can see the keyboard catch up, so
    /// the composer's own text is the signal: send the first character until the composer shows it, then the
    /// rest. A character that lands as anything else fails the test.
    func typeIntoTheComposerOnceItTakesKeys(_ field: XCUIElement, _ text: String) {
        guard let first = text.first.map(String.init) else { return }
        let before = field.value as? String
        var shown = before
        for _ in 0..<5 where shown == before {
            field.typeText(first)
            shown = waitForComposerValue(field, toLeave: before, timeout: 1)
        }
        guard shown == first else {
            XCTFail("The composer never took \(first): it shows \(String(describing: field.value))")
            return
        }
        field.typeText(String(text.dropFirst()))
    }

    /// Takes the open composer's keyboard and types a space, so the line sent starts with one and stays out of the
    /// shell's history; returns the field.
    func startComposerWithASpace() -> XCUIElement {
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitToExist(timeout: 5))
        field.tap()
        field.typeTextKeepingFirstKey(" ")
        return field
    }

    private func waitForComposerValue(_ field: XCUIElement, toLeave before: String?, timeout: TimeInterval) -> String? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            let value = field.value as? String
            if value != before { return value }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        } while Date() < deadline
        return before
    }
}
