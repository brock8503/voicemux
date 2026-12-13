import XCTest

/// The connection drops, and the link fails again while the reconnect is still loading, before its screen draws.
/// The app retries once more and the session comes back, instead of settling on "Lost the connection".
final class ReconnectSecondDropUITests: VoiceMuxUITestCase {
    @MainActor
    func testASecondDropWhileTheReconnectLoadsStillComesBack() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"editor","panes":[0]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = "50"
        // The connection drops this long after the attach, and the first reconnect drops before it draws.
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_DROP_AFTER"] = "8"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_DROP_RECONNECT"] = "1"
        launchSeededSimulatorTerminal()

        let reconnecting = app.descendants(matching: .any)["terminal.status.reconnecting"]
        let failed = app.descendants(matching: .any)["terminal.status.failed"]
        XCTAssertTrue(reconnecting.waitToExist(timeout: 30), "the connection never dropped")
        // Settled: the failure card shows, or the reconnecting status has been gone a while.
        var goneSince: Date?
        let end = Date().addingTimeInterval(40)
        while Date() < end, !failed.exists {
            if reconnecting.exists { goneSince = nil } else if goneSince == nil { goneSince = Date() }
            if let goneSince, Date().timeIntervalSince(goneSince) > 3 { break }
            Thread.sleep(forTimeInterval: 0.2)
        }
        let settled = XCTAttachment(screenshot: app.screenshot())
        settled.name = "settled"
        settled.lifetime = .keepAlways
        add(settled)

        XCTAssertFalse(failed.exists, "the second drop settled on the failure card")
        XCTAssertNotNil(goneSince, "the session never came back")
    }
}
