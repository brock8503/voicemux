import XCTest

/// A kitty picture over a slow link: its last chunk comes 12 s after its first, further behind than tmux's
/// `pause-after` age of 10 s. tmux paused the pane and dropped the rest of the upload, so the picture never arrived
/// and its cells stayed blank. GhosttyKit now asks tmux for a longer age while an upload is open, and applies the
/// rest of it however old it is, so the picture shows.
final class HeldPictureUITests: VoiceMuxUITestCase {
    /// The `kittyImage.notReceived` lines of `terminal.log.events`, oldest first.
    private func missingPictureLogLines() -> [String] {
        let probe = app.descendants(matching: .any)["terminal.log.events"].firstMatch
        guard probe.exists, let value = probe.value as? String else { return [] }
        return value.split(separator: "\n").map(String.init).filter { $0.contains(" kittyImage.notReceived ") }
    }

    @MainActor
    func testAPictureASlowLinkHoldsPastThePauseAfterAgeStillShows() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REDRAW"] = "client_pause"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_PICTURE"] = "23"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_PICTURE_HELD"] = "12"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = "40"
        launchSeededSimulatorTerminal()
        let terminal = app.otherElements["terminal.screen"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        // The upload starts three seconds into the connection and ends a second later; the check for a missing
        // picture waits 0.3 s after its placeholders.
        RunLoop.current.run(until: Date().addingTimeInterval(8))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "held-picture"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertEqual(missingPictureLogLines(), [], "the picture never arrived")
    }
}
