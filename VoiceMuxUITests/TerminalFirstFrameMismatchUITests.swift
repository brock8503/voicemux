import XCTest

/// A pane whose renderer draws a frame a row taller or shorter than the surface it waits for (build 504384: a
/// pane-border-status row) shows that frame and takes typing once it is slow, rather than staying blank and failing
/// at its deadline with every key refused. The skew is forced with `VOICEMUX_UI_TEST_FIRST_FRAME_HEIGHT_SKEW_PX`.
final class TerminalFirstFrameMismatchUITests: VoiceMuxUITestCase {
    func testAFirstFrameARowOffShowsThePaneAndTakesTyping() throws {
        app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
        app.launchEnvironment["VOICEMUX_UI_TEST_INPUT_READY"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_FIRST_FRAME_HEIGHT_SKEW_PX"] = "48"
        app.launchEnvironment["VOICEMUX_UI_TEST_FIRST_FRAME_FAIL_MS"] = "6000"
        app.launch()
        let session = app.descendants(matching: .any)["library.session.resume"].firstMatch
        XCTAssertTrue(session.waitToExist(timeout: 5))
        session.tap()

        let ready = app.descendants(matching: .any)["terminal.input.ready"].firstMatch
        guard ready.waitForExistence(timeout: 8) else {
            return XCTFail("the pane never took input: \(try loggedEvents())")
        }
        XCTAssertFalse(app.staticTexts.matching(identifier: "terminal.status.failed").firstMatch.exists, "repair panel")
        let events = try loggedEvents()
        let mismatch = try XCTUnwrap(events.first { $0.contains("pane.firstFrameMismatch") }, "\(events)")
        XCTAssertTrue(mismatch.contains("expected="), mismatch)
        XCTAssertFalse(events.contains { $0.contains("pane.presentationFailed") }, "\(events)")

        // Past the fail deadline it still takes input: the pane never failed.
        RunLoop.current.run(until: Date().addingTimeInterval(4.5))
        XCTAssertTrue(ready.exists, "input went away")
        XCTAssertFalse(app.staticTexts.matching(identifier: "terminal.status.failed").firstMatch.exists, "repair panel")
    }

    /// The lines of the `terminal.log.events` probe.
    private func loggedEvents() throws -> [String] {
        let events = app.descendants(matching: .any)["terminal.log.events"].firstMatch
        XCTAssertTrue(events.waitToExist(timeout: 5), "no log events probe")
        return (events.value as? String)?.split(separator: "\n").map(String.init) ?? []
    }
}
