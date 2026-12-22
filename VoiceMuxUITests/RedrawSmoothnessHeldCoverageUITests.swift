import XCTest

// The held-frame coverage check (`assertHeldFramesCover`) over the baseline transitions other than rotation: a frame
// held over any of them shows the rows the pane showed and covers its window. A transition that holds no frame passes;
// its report says so.
extension RedrawSmoothnessUITests {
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
}
