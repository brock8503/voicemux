import XCTest

/// A reconnect builds the terminal's screen again with a terminal that knows no window or pane names yet. The
/// location bar keeps the session's last location until the new terminal knows its own, so it never drops to the
/// session's name alone and comes back.
final class ReconnectLocationTitleUITests: VoiceMuxUITestCase {
    @MainActor
    func testTheLocationBarKeepsItsWindowThroughAReconnect() throws {
        try assertTheWindowSegmentStaysThroughAReconnect(settlingFor: 4)
    }

    /// Over a slow link the new terminal learns its window and panes' names well after its screen is up, with
    /// the reconnect's history: the bar keeps the last location until then, however long hydrating takes.
    @MainActor
    func testTheLocationBarKeepsItsWindowThroughASlowReconnect() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_NETWORK"] = "seed=3,latency=1200-1200"
        try assertTheWindowSegmentStaysThroughAReconnect(settlingFor: 8)
    }

    @MainActor
    private func assertTheWindowSegmentStaysThroughAReconnect(settlingFor settle: TimeInterval) throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"editor","panes":[0]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = "50"
        // The connection drops this long after the attach; the app reconnects by itself.
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_DROP_AFTER"] = "8"
        launchSeededSimulatorTerminal()
        let window = app.buttons["terminal.navigation.title"]
        let named = NSPredicate(format: "label == %@", "editor")
        let shown = expectation(for: named, evaluatedWith: window)
        wait(for: [shown], timeout: 20)

        let reconnecting = app.descendants(matching: .any)["terminal.status.reconnecting"]
        XCTAssertTrue(reconnecting.waitToExist(timeout: 30), "the connection never dropped")
        // Every label the window segment shows from the drop until well after the reconnect.
        var labels: [String] = []
        let end = Date().addingTimeInterval(60)
        var reconnectedAt: Date?
        while Date() < end {
            labels.append(window.exists ? window.label : "<none>")
            if reconnectedAt == nil, !reconnecting.exists { reconnectedAt = Date() }
            if let reconnectedAt, Date().timeIntervalSince(reconnectedAt) > settle { break }
        }
        add(XCTAttachment(string: labels.joined(separator: "\n")))
        XCTAssertNotNil(reconnectedAt, "the session never reconnected")
        XCTAssertGreaterThan(labels.count, 5, "too few samples to tell")
        XCTAssertEqual(Set(labels), ["editor"], "the window segment changed through the reconnect: \(labels)")
    }
}
