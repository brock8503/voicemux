import XCTest

/// Under a `pane-border-status` line tmux's pane is a row shorter than its layout cell, which the screen lays it out
/// in. Its first frame comes at the size it is waited for at, so after the 15 s the wait allows the pane shows its
/// rows, not "Terminal did not publish its first frame".
final class PaneBorderStatusUITests: VoiceMuxUITestCase {
    func testAPaneUnderABorderStatusLineShowsItsFirstFrame() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_OPTIONS"] = #"{"pane-border-status":"top"}"#
        launchSeededSimulatorTerminal()

        let failed = app.staticTexts.matching(identifier: "terminal.status.failed")
        let deadline = Date().addingTimeInterval(18)
        while Date() < deadline, !failed.firstMatch.exists {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        let shown = failed.allElementsBoundByIndex.map { $0.label }.filter { !$0.isEmpty }
        XCTAssertFalse(failed.firstMatch.exists, "the pane failed to show: \(shown)")
        XCTAssertTrue(
            app.descendants(matching: .any)["terminal.input.ready"].firstMatch.exists, "the pane never took input"
        )
    }
}
