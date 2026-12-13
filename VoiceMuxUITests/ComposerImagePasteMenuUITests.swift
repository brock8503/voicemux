import XCTest

/// A picture pasted into the composer leaves no edit menu behind. On iOS 18 the menu (Paste, AutoFill) came back
/// over the new chip, so a tap on the chip pasted the picture again instead of opening it.
extension VoiceMuxAppUITests {
    func testAPastedPictureLeavesNoEditMenuOverItsChip() {
        launchSeededSimulatorTerminal()
        XCTAssertTrue(app.otherElements["terminal.screen"].waitToExist(timeout: 5))
        hideKeyboardIfPresent()
        app.buttons["terminal.composer.toggle"].tap()
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitToExist(timeout: 3))
        field.tap()
        pasteSolidPicture(.red, into: field)

        let chips = app.buttons.matching(NSPredicate(format: "label == %@", "Preview Pasted image"))
        let chip = chips.firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 10))
        let ready = NSPredicate(format: "isEnabled == true")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: ready, evaluatedWith: chip)], timeout: 10), .completed)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "after the paste"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertEqual(app.menuItems.count, 0, "an edit menu is showing over the composer after the paste")

        chip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let pager = app.descendants(matching: .any)["terminal.attachments.preview.pager"].firstMatch
        XCTAssertTrue(pager.waitForExistence(timeout: 5), "the chip didn't open its picture")
        XCTAssertEqual(chips.count, 1, "the tap pasted the picture again")
    }
}
