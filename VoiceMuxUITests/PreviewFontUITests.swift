import XCTest

/// A file's preview is in the terminal's size: the server's `@voicemux-font-size`, drawn as Ghostty draws it.
final class PreviewFontUITests: VoiceMuxUITestCase {
    func testAFilesPreviewIsTheTerminalsSize() {
        // 18 of Ghostty's points are 24 on screen (96 dpi against 72).
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_OPTIONS"] = #"{"@voicemux-theme":"dracula","@voicemux-font-size":"18"}"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REDRAW"] = ""
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WRAPPED_PATH"] = "/home/dev/Development/scratch/voicemux-paths/main.swift"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WRAPS_PATH_ITSELF"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_PREVIEW_STUBS"] = "1"
        launchSeededSimulatorTerminal()
        let terminal = app.otherElements["terminal.screen"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.30)).tap()

        let content = app.descendants(matching: .any)["terminal.preview.content"].firstMatch
        XCTAssertTrue(content.waitForExistence(timeout: 8), "no text preview opened")
        // The stand-in file's second line, a lone "{": one row of text.
        let line = content.staticTexts.matching(NSPredicate(format: "label == '{'")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 8), "the page's one-row line isn't there")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "preview-at-18"
        shot.lifetime = .keepAlways
        add(shot)
        // One row of text at 24 points stands about 29 tall; the old page's 18 stood about 22.
        let height = line.frame.height
        XCTAssertGreaterThan(height, 26, "the line is \(height) tall: smaller than the terminal's text")
        XCTAssertLessThan(height, 40, "the line is \(height) tall: larger than one row of the terminal's text")
    }
}
