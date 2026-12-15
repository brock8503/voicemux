import XCTest

/// The agent drawer's composer through the keyboard, typing, growth, sending and turning the phone, each step
/// followed by the layout checker (`assertLayoutInvariants`). The simulated server follows the client's size, so a
/// resize would show in the log.
///
/// While the drawer holds the keyboard it is a modal sheet, and XCUITest sees nothing behind it: not the terminal's
/// probes, so a step there checks the drawer's own layout only. The log's events and the pane's viewport moves add
/// up, so a step with the keyboard down, where the probes show again, checks that nothing since the drawer opened
/// resized the pane or moved its viewport.
@MainActor
final class AgentDrawerLayoutMatrixUITests: AgentUITestCase {
    private var field: XCUIElement { app.textViews["agent.composer.field"] }
    private var drawer: XCUIElement { app.descendants(matching: .any)["agent.drawer"].firstMatch }

    /// The drawer opened, its composer focused, typed in, its keyboard hidden by a swipe down on the drawer, brought
    /// back by a tap, and a message sent.
    func testTheDrawersComposerKeepsItsPlaceThroughTheKeyboardAndSending() {
        launchForLayout()
        let opened = layoutMark()
        openAgentDrawer()
        check("drawer_open", since: opened, keyboardUp: false)

        focusDrawerComposer()
        check("keyboard_up", keyboardUp: true)

        field.typeText("what is running in this pane")
        check("typed_one_line", keyboardUp: true)

        drawer.swipeDown()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), "the swipe left the keyboard up")
        XCTAssertTrue(drawer.exists, "the first swipe docked the drawer")
        check("keyboard_down_by_a_swipe", since: opened, keyboardUp: false)

        focusDrawerComposer()
        check("keyboard_up_again", keyboardUp: true)

        app.buttons["agent.composer.send"].tap()
        // 10 s: a Mac swapping hard took just over 5 to show the send (train118).
        XCTAssertTrue(waitForTransportLog(containing: "what is running in this pane", timeout: 10), "\(transportLog())")
        check("sent", keyboardUp: true)

        drawer.swipeDown()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), "the swipe left the keyboard up")
        check("keyboard_down_after_sending", since: opened, keyboardUp: false)
    }

    /// A draft of eight lines grows the composer to its six-line cap and keeps its send row over the keyboard, and
    /// sending it brings the composer back down onto the keyboard.
    func testATallDraftKeepsTheDrawersSendRowAboveTheKeyboard() {
        launchForLayout()
        let opened = layoutMark()
        openAgentDrawer()
        focusDrawerComposer()

        field.typeText((1...8).map { "line \($0) of a long question" }.joined(separator: "\n"))
        check("typed_eight_lines", keyboardUp: true)

        app.buttons["agent.composer.send"].tap()
        XCTAssertTrue(waitForTransportLog(containing: "line 8 of a long question", timeout: 5), "\(transportLog())")
        check("sent_tall_draft", keyboardUp: true)

        // The transcript holds the long message now, so a swipe on the drawer scrolls it: the grabber hides the keys.
        dragComposerGrabber(prefix: "agent.composer")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), "the grabber left the keyboard up")
        check("keyboard_down_after_the_tall_draft", since: opened, keyboardUp: false)
    }

    /// Turning the phone with the drawer's keyboard up keeps the composer on the keyboard both ways.
    func testTurningWithTheDrawersKeyboardUp() {
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        launchForLayout()
        openAgentDrawer()
        focusDrawerComposer()
        field.typeText("turning")

        for (name, orientation) in [("landscape", UIDeviceOrientation.landscapeLeft), ("portrait", .portrait)] {
            XCUIDevice.shared.orientation = orientation
            let wantsLandscape = orientation.isLandscape
            let deadline = Date().addingTimeInterval(5)
            while (app.frame.width > app.frame.height) != wantsLandscape, Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            }
            XCTAssertEqual(app.frame.width > app.frame.height, wantsLandscape, "the app didn't turn: \(app.frame)")
            XCTAssertTrue(app.keyboards.firstMatch.waitToExist(timeout: 5), "the keyboard went away on turning")
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            check("turned_\(name)", keyboardUp: true)
        }
    }

    // MARK: Helpers

    /// The scripted agent on a simulated server whose pane follows the client's size, with some history, docked.
    private func launchForLayout() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REDRAW"] = ""
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = "100"
        launchWithAgentScript("echo", tmuxWindows: #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#)
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        XCTAssertTrue(
            app.descendants(matching: .any)["terminal.log.events"].firstMatch.waitToExist(timeout: 5),
            "no terminal.log.events probe"
        )
    }

    /// Taps the drawer's composer and waits for the keyboard.
    private func focusDrawerComposer(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(field.waitToExist(timeout: 3), "no drawer composer", file: file, line: line)
        field.tap()
        XCTAssertTrue(
            app.keyboards.firstMatch.waitToExist(timeout: 5), "the drawer's composer took no keyboard",
            file: file, line: line
        )
        continuePastKeyboardTutorial()
    }

    /// The checker after a step with the drawer open. With `since`, the terminal's probes are on screen, and nothing
    /// since that mark may have resized the pane or moved its viewport; without it, the drawer holds the keyboard
    /// and hides them, so the step checks the drawer's layout alone.
    private func check(
        _ step: String, since mark: LayoutMark? = nil, keyboardUp: Bool,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        assertLayoutInvariants(
            .agent, after: step, since: mark ?? LayoutMark(eventNumber: 0, unheldViewportMoves: nil),
            expect: LayoutExpectations(
                composerOpen: true, keyboardUp: keyboardUp, allowedViewportMoves: mark == nil ? nil : 0,
                forbidsTmuxResize: mark != nil, requiresHistoryKey: false
            ),
            file: file, line: line
        )
    }
}
