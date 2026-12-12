import XCTest

/// Something that just failed and may work on another try shows as one toast at the top, and goes by itself.
final class ToastUITests: VoiceMuxUITestCase {
    private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testAFailedSplitShowsAToastAtTheTop() {
        for theme in ["dracula", "voicemuxLight"] {
            app.terminate()
            app.launchEnvironment["VOICEMUX_UI_TEST_THEME"] = theme
            app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
                #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
            app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_FAIL"] = "split-window"
            launchSeededSimulatorTerminal()

            app.buttons["terminal.navigation"].tap()
            let window = app.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH 'terminal.navigation.window.' AND NOT identifier ENDSWITH '.connect'"
            )).firstMatch
            XCTAssertTrue(window.waitForExistence(timeout: 3))
            window.tap()
            let split = app.buttons["terminal.navigation.split-right"]
            XCTAssertTrue(split.waitForExistence(timeout: 2))
            split.tap()

            let toast = app.descendants(matching: .any)["toast"].firstMatch
            XCTAssertTrue(toast.waitForExistence(timeout: 5), "no toast")
            XCTAssertEqual(app.staticTexts["toast.text"].firstMatch.label, "Couldn’t split the pane")
            XCTAssertLessThan(toast.frame.minY, app.windows.firstMatch.frame.midY, "the toast isn't at the top")
            attach("split-failed-\(theme)")
            XCTAssertTrue(toast.waitForNonExistence(timeout: 6), "the toast didn't go by itself")
        }
    }
}
