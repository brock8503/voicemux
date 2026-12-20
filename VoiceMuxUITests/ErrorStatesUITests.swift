import XCTest

/// A pane's first frame that comes late or never. The empty and error states' screens are ErrorStatesAppTests.
final class ErrorStatesUITests: VoiceMuxUITestCase {
    /// A pane whose first frame comes later than 2 s, as on a slow or busy device, isn't a disconnection: it stays
    /// "Opening" and shows once the frame comes, with no repair panel, and the log says it was slow. It used to fail
    /// at 2 s with "Something went wrong with this session." though the session was attached.
    func testAFirstFrameLaterThanTwoSecondsShowsThePaneNotTheDisconnectedPanel() throws {
        launchWithFirstFrame(delayMs: 4000)
        XCTAssertTrue(app.descendants(matching: .any)["terminal.input.ready"].waitForExistence(timeout: 15), "the pane never got ready")
        XCTAssertFalse(app.descendants(matching: .any)["terminal.status.failed"].exists, "the late frame showed the repair panel")
        let events = try loggedEvents()
        XCTAssertEqual(events.filter { $0.contains("pane.firstFrameSlow") }.count, 1, "\(events)")
        XCTAssertFalse(events.contains { $0.contains("pane.presentationFailed") }, "\(events)")
    }

    /// A first frame that doesn't come by the fail deadline (shortened here to 3 s) is a broken renderer: the repair
    /// panel shows, and the log says it was the first frame's deadline.
    func testAFirstFramePastItsFailDeadlineShowsTheDisconnectedPanel() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_FIRST_FRAME_FAIL_MS"] = "3000"
        launchWithFirstFrame(delayMs: 6000)
        let failed = app.staticTexts.matching(identifier: "terminal.status.failed")
        XCTAssertTrue(failed.firstMatch.waitToExist(timeout: 10), "no repair panel")
        let shown = failed.allElementsBoundByIndex.map { $0.label }
        XCTAssertTrue(shown.contains("Reconnect to open it again."), "the panel said \(shown)")
        let failure = try XCTUnwrap(try loggedEvents().first { $0.contains("pane.presentationFailed") })
        XCTAssertTrue(failure.contains("cause=first_frame_timeout"), failure)
        XCTAssertTrue(failure.contains("published=false"), failure)
    }

    /// Opens the seeded session with each pane's first frame held back `delayMs` (`VOICEMUX_UI_TEST_FIRST_FRAME_DELAY_MS`).
    private func launchWithFirstFrame(delayMs: Int) {
        app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
        app.launchEnvironment["VOICEMUX_UI_TEST_INPUT_READY"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_FIRST_FRAME_DELAY_MS"] = "\(delayMs)"
        app.launch()
        let session = app.descendants(matching: .any)["library.session.resume"].firstMatch
        XCTAssertTrue(session.waitToExist(timeout: 5))
        session.tap()
    }

    /// The lines of the `terminal.log.events` probe.
    private func loggedEvents() throws -> [String] {
        let events = app.descendants(matching: .any)["terminal.log.events"].firstMatch
        XCTAssertTrue(events.waitToExist(timeout: 5), "no log events probe")
        return (events.value as? String)?.split(separator: "\n").map(String.init) ?? []
    }
}
