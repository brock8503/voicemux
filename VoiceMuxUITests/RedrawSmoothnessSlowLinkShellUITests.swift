import XCTest

/// Switches between a zoomed window's shell panes over a slow link.
extension RedrawSmoothnessUITests {
    /// Switches to the hidden pane of a zoomed window whose shell is at its prompt, and back, over a link 300 ms each
    /// way, as a phone's: the app shows the pane at once, and tmux's widening of it comes a round trip later. A shell
    /// doesn't reprint for that, so the switch's hold waits for the size itself and ends once the pane has it
    /// (`sized`). It ended on quiet at 120 ms, before the size came: the pane went blank, then showed its rows out
    /// of place until the size came.
    @MainActor
    func testASwitchToAShellsHiddenPaneOverASlowLinkHoldsUntilThePaneHasItsSize() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_ZOOM_BY_DEFAULT"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_NETWORK"] = "latency=300-300"
        launch(redraw: "", panes: [0, 1])
        for index in [1, 0] {
            let mark = try eventMark()
            goToPane(at: index)
            let hold = try waitForEvent(
                "redraw.settled", since: mark, where: { $0["pane"] == "\(index)" && $0["cause"] == "pane_switch" },
                timeout: 10
            )
            XCTAssertEqual(hold["ended"], "sized", "the switch to pane \(index) ended before its size: \(hold)")
            XCTAssertEqual(currentPaneIndex(), index, "the switch didn't make pane \(index) current")
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        }
    }
}
