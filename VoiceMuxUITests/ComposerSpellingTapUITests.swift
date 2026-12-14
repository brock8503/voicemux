import XCTest

/// Tapping an underlined word in the composer offers its replacements in the spelling row every time, and never
/// leaves the word selected under iOS's own edit menu. Each tap lands somewhere across "teh"; the composer's probe
/// (`terminal.composer.spelling.flagged`'s label) says where the caret went and whether the app judged that
/// selection, so a miss is told apart from a tap that landed beside the word.
@MainActor
extension VoiceMuxAppUITests {
    func testEveryTapOnAnUnderlinedWordOffersItsReplacements() {
        XCUIDevice.shared.orientation = .portrait
        launchSimulatedTerminalForLayout()
        openTerminalComposer()
        focusComposer(.terminal)
        let field = composerField(.terminal)
        field.typeTextKeepingFirstKey("so teh please refacter ")
        let probe = app.descendants(matching: .any)["terminal.composer.spelling.flagged"]
        XCTAssertTrue(probe.waitForValue("teh refacter", timeout: 5), "underlined \(probe.value ?? "")")

        let row = app.buttons["terminal.composer.spelling.guess.0"]
        // "teh" is characters 3 to 5: its first, middle and last, then again, as a finger lands anywhere on it.
        let taps = [3, 4, 5, 4, 3, 5, 4, 4]
        var trials: [String] = []
        var misses: [String] = []
        for (number, index) in taps.enumerated() {
            // A finger taps a still word: the composer moves while the row opens or closes.
            let frame = settledFrame(of: field)
            tapCharacter(index, in: field)
            let shown = row.waitToExist(timeout: 3)
            // iOS's menu comes within a moment of the tap, if it comes.
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            let selection = probe.label
            let menu = app.menuItems.count
            let trial = "tap \(number) at \(index) on \(frame): row \(shown), selection \(selection), menu \(menu)"
            trials.append(trial)
            let parts = selection.split(separator: ",")
            let caret = parts.first.flatMap { Int($0) } ?? -1
            let length = parts.count > 1 ? Int(parts[1]) ?? -1 : -1
            // On the word's letters, the caret goes to its start or end (3...6) with nothing selected, and the row
            // shows. A tap that left the caret anywhere else missed.
            if !(3...6).contains(caret) || length != 0 || !shown { misses.append(trial) }
            if menu > 0 || selection.hasSuffix("skipped") { misses.append(trial) }
            if let left = closeRow(row, in: field) {
                trials.append("  reset after tap \(number): \(left)")
                misses.append("reset after tap \(number): \(left)")
            }
        }
        let log = XCTAttachment(string: "field \(field.frame)\n" + trials.joined(separator: "\n"))
        log.name = "spelling-taps.txt"
        log.lifetime = .keepAlways
        add(log)
        XCTAssertTrue(misses.isEmpty, "taps on teh that missed:\n" + misses.joined(separator: "\n"))
    }

    /// A quick double tap on the word the row offers leaves the row up with no menu over it. Its first tap is the
    /// composer's; under XCUITest its second, a tap count of 2 left to the text view, brings no menu either.
    func testDoubleTappingTheOfferedWordShowsNoEditMenuOverTheRow() {
        XCUIDevice.shared.orientation = .portrait
        launchSimulatedTerminalForLayout()
        openTerminalComposer()
        focusComposer(.terminal)
        let field = composerField(.terminal)
        field.typeTextKeepingFirstKey("so teh please refacter ")
        let probe = app.descendants(matching: .any)["terminal.composer.spelling.flagged"]
        XCTAssertTrue(probe.waitForValue("teh refacter", timeout: 5), "underlined \(probe.value ?? "")")
        let row = app.buttons["terminal.composer.spelling.guess.0"]

        for index in [4, 5] {
            XCTAssertNil(closeRow(row, in: field), "the row didn't close before the taps at \(index)")
            tapCharacter(index, in: settled(field))
            XCTAssertTrue(row.waitToExist(timeout: 3), "first tap at \(index): no row, \(probe.label)")
            let width = settled(field).frame.width / 46
            field.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
                .withOffset(CGVector(dx: 4 + width * (CGFloat(index) + 0.5), dy: 0)).doubleTap()
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            XCTAssertEqual(app.menuItems.count, 0, "double tap at \(index): edit menu over the row, \(probe.label)")
            XCTAssertTrue(row.exists, "double tap at \(index): the row went, \(probe.label)")
        }
    }

    /// A second tap on the word lands on the caret the first one left there: iOS would show its edit menu over the
    /// spelling row. The row stays and no menu comes, each time.
    func testTappingAnUnderlinedWordAgainShowsNoEditMenuOverTheRow() {
        XCUIDevice.shared.orientation = .portrait
        launchSimulatedTerminalForLayout()
        openTerminalComposer()
        focusComposer(.terminal)
        let field = composerField(.terminal)
        field.typeTextKeepingFirstKey("so teh please refacter ")
        let probe = app.descendants(matching: .any)["terminal.composer.spelling.flagged"]
        XCTAssertTrue(probe.waitForValue("teh refacter", timeout: 5), "underlined \(probe.value ?? "")")
        let row = app.buttons["terminal.composer.spelling.guess.0"]

        for index in [5, 4, 3] {
            XCTAssertNil(closeRow(row, in: field), "the row didn't close before the taps at \(index)")
            tapCharacter(index, in: settled(field))
            XCTAssertTrue(row.waitToExist(timeout: 3), "first tap at \(index): no row, \(probe.label)")
            tapCharacter(index, in: settled(field))
            // iOS's menu comes within a moment of the tap, if it comes.
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            XCTAssertEqual(app.menuItems.count, 0, "second tap at \(index): edit menu over the row, \(probe.label)")
            XCTAssertTrue(row.exists, "second tap at \(index): the row went, \(probe.label)")
        }

        // A press right after the tap still gets iOS's menu, to paste or select.
        let word = field.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: 4 + field.frame.width / 46 * 4.5, dy: 0))
        word.press(forDuration: 1)
        let menu = app.menuItems.firstMatch.waitToExist(timeout: 3)
        XCTAssertTrue(menu, "a press on the word got no menu, \(probe.label)")
    }

    /// Taps the end of "please", off the word, and says what was left if the row didn't close or a menu came. A tap
    /// on the front of "please" with the caret at the end of "teh" is unreliable under XCUITest whatever the app
    /// does: iOS now and then keeps the caret and shows its Select menu, or puts it at the end of the text, with
    /// the words spelled right and no row too. A tap on the word's last letter was not.
    private func closeRow(_ row: XCUIElement, in field: XCUIElement) -> String? {
        tapCharacter(12, in: settled(field))
        if row.waitForNonExistence(timeout: 3), app.menuItems.count == 0 { return nil }
        return "row \(row.exists), menu \(app.menuItems.count)"
    }

    private func settled(_ element: XCUIElement) -> XCUIElement {
        _ = settledFrame(of: element)
        return element
    }

    /// `element`'s frame once it has stayed put for 0.6 s (at most 3 s): the composer moves as the row opens or closes.
    private func settledFrame(of element: XCUIElement) -> CGRect {
        var last = element.frame
        var stillSince = Date()
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, Date().timeIntervalSince(stillSince) < 0.6 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            let now = element.frame
            if now != last { last = now; stillSince = Date() }
        }
        return last
    }
}
