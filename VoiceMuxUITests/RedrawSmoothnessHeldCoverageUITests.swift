import XCTest

// The held-frame coverage check (`assertHeldFramesCover`) over the baseline transitions other than rotation: a frame
// held over any of them shows the rows the pane showed and covers its window. A transition that holds no frame passes;
// its report says so.
extension RedrawSmoothnessUITests {
    /// The keyboard up and down: tmux isn't resized, so nothing should be held, and anything held covers the pane.
    @MainActor
    func testTheKeyboardsHeldFramesCoverThePane() throws {
        launch(redraw: "reprint_on_resize", scrollback: 300)
        let rise = try sampleHeldCoverage(for: 3) { showKeyboard() }
        let fall = try sampleHeldCoverage(for: 3) { hideKeyboard() }
        assertHeldFramesCover([("keyboard_up", rise), ("keyboard_down", fall)], mustHold: false)
    }

    /// A reconnect while scrolled up with a spinner: a frame held over the restored place covers the pane.
    @MainActor
    func testAReconnectsHeldFrameCoversThePane() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_DROP_AFTER"] = "\(Self.scrolledDropAfter)"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_PRINT_DURING_DROP"] = "25"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_DISTURB_AFTER_RECONNECT"] = "1"
        launch(redraw: "spinner_fps=12", scrollback: 600)
        try scrollUpIntoHistory(atLeast: 1, maxSwipes: 4)
        let reconnecting = app.descendants(matching: .any)["terminal.status.reconnecting"]
        // The pane's probes are gone while the connection is down, so sampling starts once it is back.
        let reconnect = try sampleHeldCoverage(for: 8, untilHoldEnds: true) {
            XCTAssertTrue(reconnecting.waitToExist(timeout: 30), "the connection never dropped")
            XCTAssertTrue(reconnecting.waitForNonExistence(timeout: 30), "the session never reconnected")
        }
        assertHeldFramesCover([("reconnect", reconnect)], mustHold: false)
    }

    /// A full-screen program's entry: a frame held over its first repaint covers the pane. It is measured from the
    /// held view's own placement (the probe's heldShown and heldCover), and a held picture of the program's screen
    /// from its top (heldAlternate): the shell's band before the entry sat a window down its tall grid.
    @MainActor
    func testAFullScreenProgramsEntryHeldFrameCoversThePane() throws {
        launch(redraw: "alternate_after=12", scrollback: 100)
        let entry = try sampleHeldCoverage(for: 20, untilHoldEnds: true) {}
        assertHeldFramesCover([("alternate_entry", entry)], mustHold: false)
    }
}
