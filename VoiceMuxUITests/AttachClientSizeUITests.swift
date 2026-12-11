import XCTest

/// An attach sends tmux one size: the one it attaches at. The screen's first measurement can come before its bars lay
/// out (37 rows, then 33 in the simulator); attaching at that one sent the second size just after ready, and tmux's
/// resize made the client pause and recapture every pane, on every attach.
final class AttachClientSizeUITests: VoiceMuxUITestCase {
    private var terminal: XCUIElement { app.otherElements["terminal.screen"].firstMatch }

    /// `name key=value...` for each event the log events probe keeps, oldest first.
    private func events() -> [(name: String, line: String)] {
        let probe = app.descendants(matching: .any)["terminal.log.events"].firstMatch
        XCTAssertTrue(probe.waitForExistence(timeout: 5), "no log events probe")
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
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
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

    /// A window last seen zoomed (one pane), so the attach goes tall at once rather than once tmux says unsplit.
    func testAnAttachSendsNoSecondSizeAndPausesNoPane() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REMEMBERED_SPLIT"] = "0"
        let attach = attach(panes: "[0]")
        let summary = attach.map(\.line).joined(separator: "\n")
        let sent = attach.filter { $0.name == "clientSize.sent" }.count
        XCTAssertEqual(sent, 0, "the attach sent a second size:\n\(summary)")
        XCTAssertEqual(attach.filter { $0.name == "pane.paused" }.count, 0, "the attach paused a pane:\n\(summary)")
    }

    func testASplitAttachSendsNoSecondSizeAndPausesNoPane() {
        let attach = attach(panes: "[0,1]")
        let summary = attach.map(\.line).joined(separator: "\n")
        let sent = attach.filter { $0.name == "clientSize.sent" }.count
        XCTAssertEqual(sent, 0, "the attach sent a second size:\n\(summary)")
        XCTAssertEqual(attach.filter { $0.name == "pane.paused" }.count, 0, "the attach paused a pane:\n\(summary)")
    }
}
