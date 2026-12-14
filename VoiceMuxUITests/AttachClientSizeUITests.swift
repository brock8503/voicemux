import XCTest

/// An attach sends tmux one size: the one it attaches at. The screen's first measurement can come before its bars lay
/// out (37 rows, then 33 in the simulator); attaching at that one sent the second size just after ready, and tmux's
/// resize made the client pause and recapture every pane, on every attach.
///
/// On tmux 3.2 and later (the simulated server is 3.4 here) GhosttyKit pauses each pane once before its first
/// hydration, so newer output waits for the snapshot: an attach pauses every pane once, and a recapture would pause
/// it a second time.
final class AttachClientSizeUITests: VoiceMuxUITestCase {
    private var terminal: XCUIElement { app.otherElements["terminal.screen"].firstMatch }

    /// `name key=value...` for each event the log events probe keeps, oldest first.
    private func events() -> [(name: String, line: String)] {
        let probe = app.descendants(matching: .any)["terminal.log.events"].firstMatch
        XCTAssertTrue(probe.waitToExist(timeout: 5), "no log events probe")
        let text = probe.value as? String ?? ""
        return text.split(separator: "\n").compactMap { line in
            let words = line.split(separator: " ")
            return words.count >= 2 ? (String(words[1]), String(line)) : nil
        }
    }

    private func attach(panes: String) -> [(name: String, line: String)] {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":"# + panes + "}]"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REDRAW"] = "client_pause"
        launchSeededSimulatorTerminal()
        XCTAssertTrue(terminal.waitToExist(timeout: 10))
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        let attach = events().filter {
            ["clientSize.policy", "clientSize.sent", "pane.paused", "redraw.settled"].contains($0.name)
        }
        let attachment = XCTAttachment(string: attach.map(\.line).joined(separator: "\n"))
        attachment.name = "attach"
        attachment.lifetime = .keepAlways
        add(attachment)
        return attach
    }

    /// Each of `panes` paused once, for its first hydration, and none again for a recapture.
    private func assertEachPanePausedOnlyForItsHydration(
        _ attach: [(name: String, line: String)], panes: [String], _ summary: String
    ) {
        let paused = attach.filter { $0.name == "pane.paused" }.map(\.line)
        for pane in panes {
            let count = paused.filter { $0.hasSuffix("pane=\(pane)") || $0.contains("pane=\(pane) ") }.count
            XCTAssertEqual(count, 1, "pane \(pane) didn't pause once, for its hydration:\n\(summary)")
        }
        XCTAssertEqual(paused.count, panes.count, "the attach paused a pane again:\n\(summary)")
    }

    /// A window last seen zoomed (one pane), so the attach goes tall at once rather than once tmux says unsplit.
    func testAnAttachSendsNoSecondSizeAndPausesItsPaneOnlyToHydrateIt() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REMEMBERED_SPLIT"] = "0"
        let attach = attach(panes: "[0]")
        let summary = attach.map(\.line).joined(separator: "\n")
        let sent = attach.filter { $0.name == "clientSize.sent" }.count
        XCTAssertEqual(sent, 0, "the attach sent a second size:\n\(summary)")
        assertEachPanePausedOnlyForItsHydration(attach, panes: ["0"], summary)
    }

    func testASplitAttachSendsNoSecondSizeAndPausesEachPaneOnlyToHydrateIt() {
        let attach = attach(panes: "[0,1]")
        let summary = attach.map(\.line).joined(separator: "\n")
        let sent = attach.filter { $0.name == "clientSize.sent" }.count
        XCTAssertEqual(sent, 0, "the attach sent a second size:\n\(summary)")
        assertEachPanePausedOnlyForItsHydration(attach, panes: ["0", "1"], summary)
    }
}
