import XCTest

/// The user's rule for the drawer (2026-12-17): the transcript, text and icons alike, is gone before it reaches the
/// grabber's drag area. Nothing of a row draws in, beside or above the drag area while the history scrolls.
@MainActor
final class AgentDrawerDragAreaUITests: AgentUITestCase {
    func testTheTranscriptStartsBelowTheDragAreaInDracula() { checkDragArea(theme: "dracula") }

    func testTheTranscriptStartsBelowTheDragAreaInLatte() { checkDragArea(theme: "latte") }

    private func checkDragArea(theme: String) {
        if theme == "latte" {
            app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_OPTIONS"] = #"{"@voicemux-theme":"latte"}"#
        }
        launchWithAgentScript("review-approval-after-messages", recordControl: true)
        openAgentDrawer()
        let transcript = app.descendants(matching: .any)["agent.transcript"].firstMatch
        let grabber = app.buttons["Sheet Grabber"]
        XCTAssertTrue(transcript.waitToExist(timeout: 3))
        XCTAssertTrue(grabber.waitToExist(timeout: 3))
        // Part way up the history, so rows sit right under the grabber.
        let start = transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.6))
        let end = transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.42))
        start.press(forDuration: 0.05, thenDragTo: end)
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))

        XCTAssertGreaterThanOrEqual(
            transcript.frame.minY, grabber.frame.maxY - 0.5,
            "the transcript \(transcript.frame) starts inside the drag area \(grabber.frame)"
        )
        let drawer = app.descendants(matching: .any)["agent.drawer"].firstMatch
        // Beside the grabber, clear of the sheet's rounded corner and its rim.
        let besideTheGrabber = CGRect(
            x: drawer.frame.minX + 40, y: drawer.frame.minY + 3,
            width: grabber.frame.minX - 4 - drawer.frame.minX - 40, height: grabber.frame.maxY - drawer.frame.minY - 3
        )
        let screenshot = app.screenshot().image
        guard let pixels = ScreenshotPixels(screenshot, region: besideTheGrabber) else {
            return XCTFail("couldn't read \(besideTheGrabber) from the screenshot")
        }
        let shot = XCTAttachment(image: pixels.image)
        shot.name = "\(theme)-beside-the-grabber"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertNil(pixels.ink(tolerance: 24), "a row draws beside the grabber in \(besideTheGrabber)")
    }
}
