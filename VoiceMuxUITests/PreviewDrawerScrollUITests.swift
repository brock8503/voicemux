import XCTest

/// With the preview drawer at its partial height, the terminal behind it slides its bottom rows up above the
/// drawer's top edge, as it does above the keyboard: the prompt shows, the history above it still scrolls, the
/// lift follows the drawer's height, and closing the drawer puts the terminal back.
final class PreviewDrawerScrollUITests: VoiceMuxUITestCase {
    private static let path = "/home/demo/projects/voicemux/VoiceMuxApp/Sources/Preview/Components/Sheets/Drawer"
        + "/TerminalPreviewWrappedPathFixture.swift"

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// A pane full of a path to tap, with history above it, and the keyboard down.
    private func launchWithHistory() -> XCUIElement {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REDRAW"] = ""
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WRAPPED_PATH"] = Self.path
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WRAPS_PATH_ITSELF"] = "0"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = "200"
        app.launchEnvironment["VOICEMUX_UI_TEST_PREVIEW_STUBS"] = "1"
        launchSeededSimulatorTerminal()
        if app.keyboards.firstMatch.exists {
            app.buttons["terminal.keyboard"].tap()
            _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 5)
        }
        let terminal = app.otherElements["terminal.screen"].firstMatch
        XCTAssertTrue(terminal.waitToExist(timeout: 10))
        XCTAssertTrue(element("terminal.pane.document").waitToExist(timeout: 10), "no pane document probe")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        return terminal
    }

    /// One field of `terminal.pane.document`, the focused pane's scroll geometry in points.
    private func document(_ key: String) throws -> CGFloat {
        let text = try XCTUnwrap(element("terminal.pane.document").value as? String, "no pane document")
        let field = text.split(separator: ";").first { $0.hasPrefix(key + "=") }
        return CGFloat(try XCTUnwrap(field.flatMap { Double($0.dropFirst(key.count + 1)) }, "no \(key) in \(text)"))
    }

    /// Where the pane's last drawn row ends on the screen: the surface's place in the scroll view, less the
    /// scroll, plus where its content ends in it.
    private func contentBottomOnScreen() throws -> CGFloat {
        try document("screenY") + document("surfaceY") - document("offsetY") + document("contentBottom")
    }

    /// Waits until the pane's last row ends at or above `edge`; returns where it ends.
    @discardableResult
    private func waitForBottomAbove(_ edge: () -> CGFloat, timeout: TimeInterval = 5) throws -> CGFloat {
        let deadline = Date().addingTimeInterval(timeout)
        var bottom = try contentBottomOnScreen()
        while bottom > edge() + 1, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            bottom = try contentBottomOnScreen()
        }
        return bottom
    }

    /// Back into the history from the terminal above the drawer, then down to the bottom again. The first of
    /// the drag takes the slide back down, as over the keyboard; the rest scrolls the history.
    private func scrollBackAndDown(_ terminal: XCUIElement, title: XCUIElement) throws {
        let liftedOffset = try document("offsetY")
        let above = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.10))
        for _ in 0..<2 {
            above.press(forDuration: 0.05, thenDragTo: above.withOffset(CGVector(dx: 0, dy: 330)),
                        withVelocity: .slow, thenHoldForDuration: 0.15)
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        // The history scrolls through the tall grid's rest first, so the scroll view moves before the viewport's
        // rows do: each drag takes it back by about the finger's travel.
        let back = try document("offsetY")
        XCTAssertLessThan(back, liftedOffset - 400, "a drag above the drawer didn't scroll back")
        attach("scrolled-back")
        let lower = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.32))
        for _ in 0..<3 {
            lower.press(forDuration: 0.05, thenDragTo: lower.withOffset(CGVector(dx: 0, dy: -300)),
                        withVelocity: .slow, thenHoldForDuration: 0.15)
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        XCTAssertLessThanOrEqual(try waitForBottomAbove { title.frame.minY }, title.frame.minY + 1,
                                 "back at the bottom the last row is under the drawer")
        attach("back-at-the-bottom")
    }

    @MainActor
    func testThePromptRisesAboveAPreviewAtHalfHeightAndTheHistoryStillScrolls() throws {
        let terminal = launchWithHistory()
        let restingBottom = try contentBottomOnScreen()
        attach("before-the-preview")

        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.20)).tap()
        let title = element("terminal.preview.title")
        XCTAssertTrue(title.waitToExist(timeout: 5), "no preview opened")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertGreaterThan(title.frame.minY, terminal.frame.height * 0.3, "the drawer opens at half height")
        XCTAssertGreaterThan(restingBottom, title.frame.minY, "the pane's bottom wasn't under the drawer to begin with")
        let lifted = try waitForBottomAbove { title.frame.minY }
        XCTAssertLessThanOrEqual(lifted, title.frame.minY + 1, "the last row stays under the drawer")
        XCTAssertGreaterThan(try document("slide"), 0, "the pane didn't slide")
        attach("prompt-above-the-drawer")

        try scrollBackAndDown(terminal, title: title)

        // The drawer dragged up and held: the last row follows its top edge up.
        let bar = title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        bar.press(forDuration: 0.05, thenDragTo: bar.withOffset(CGVector(dx: 0, dy: -500)),
                  withVelocity: .slow, thenHoldForDuration: 0.5)
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        let grown = title.frame.minY
        attach("drawer-grown")
        let grownBar = title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grownBar.press(forDuration: 0.05, thenDragTo: grownBar.withOffset(CGVector(dx: 0, dy: 350)),
                       withVelocity: .slow, thenHoldForDuration: 0.5)
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertGreaterThan(title.frame.minY, grown + 100, "the drawer didn't come back down")
        XCTAssertLessThanOrEqual(try waitForBottomAbove { title.frame.minY }, title.frame.minY + 1,
                                 "the last row didn't follow the drawer back down")
        attach("drawer-half-again")

        // Closed, the terminal goes back where it was.
        let half = title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        half.press(forDuration: 0.05, thenDragTo: half.withOffset(CGVector(dx: 0, dy: 600)))
        XCTAssertTrue(title.waitForNonExistence(timeout: 5), "the drawer didn't close")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertEqual(try document("slide"), 0, "the pane stayed slid with the drawer gone")
        XCTAssertEqual(try contentBottomOnScreen(), restingBottom, accuracy: 1, "the terminal didn't go back")
        attach("drawer-closed")
    }

    /// With the keyboard up when the preview opens, the terminal gives it up, and the cover is the drawer's
    /// alone, never the drawer's and the keyboard's together.
    @MainActor
    func testAPreviewOpenedWithTheKeyboardUpCoversAsTheDrawerAlone() throws {
        let terminal = launchWithHistory()
        app.buttons["terminal.keyboard"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitToExist(timeout: 5), "no keyboard")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        attach("keyboard-up")

        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.12)).tap()
        let title = element("terminal.preview.title")
        XCTAssertTrue(title.waitToExist(timeout: 5), "no preview opened")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let bottom = try waitForBottomAbove { title.frame.minY }
        XCTAssertLessThanOrEqual(bottom, title.frame.minY + 1, "the last row stays under the drawer")
        // The keyboard's cover on top of the drawer's would lift the rows some 300 points more.
        XCTAssertGreaterThan(bottom, title.frame.minY - 120,
                             "the pane rose past the drawer's top edge, as by the keyboard and the drawer together")
        attach("drawer-over-the-keyboard")
    }
}
