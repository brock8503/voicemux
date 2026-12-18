import XCTest

/// The agent drawer's text scrolls up under the orb row, which floats over it with nothing behind, but stays clear
/// beside the orb and the Stop X and fades in below their row (option a, user 2026-12-18).
@MainActor
final class AgentDrawerTopFadeUITests: AgentUITestCase {
    /// With the keyboard up and the transcript swiped to its foot, its text runs under the orb row, but none of it
    /// shows beside the orb and the Stop X, while lower down it shows plainly.
    func testNoTextShowsBesideTheOrbAndStop() {
        app.launchEnvironment["VOICEMUX_UI_TEST_THEME"] = "dracula"
        launchWithAgentScript("review-approval-after-messages", recordControl: true)
        openAgentDrawer()
        let field = app.textViews["agent.composer.field"]
        XCTAssertTrue(field.waitToExist(timeout: 5))
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitToExist(timeout: 5))
        continuePastKeyboardTutorial()
        let transcript = app.descendants(matching: .any)["agent.transcript"].firstMatch
        XCTAssertTrue(transcript.waitToExist(timeout: 3))
        transcript.swipeUp()
        transcript.swipeUp()
        RunLoop.current.run(until: Date().addingTimeInterval(2))

        let drawer = app.descendants(matching: .any)["agent.drawer"].firstMatch
        let orb = app.buttons["agent.drawer.voice"]
        let stop = app.buttons["agent.drawer.stop"]
        XCTAssertTrue(orb.waitToExist(timeout: 3))
        let left = drawer.frame.minX + 16
        let width = (stop.exists ? stop.frame.minX : orb.frame.minX) - 16 - left
        let besideTheOrb = CGRect(
            x: left, y: drawer.frame.minY + 32, width: width, height: orb.frame.maxY - drawer.frame.minY - 32
        )
        let lowerDown = CGRect(x: left, y: transcript.frame.midY, width: width, height: besideTheOrb.height)

        let screenshot = app.screenshot().image
        guard let beside = ScreenshotPixels(screenshot, region: besideTheOrb),
              let lower = ScreenshotPixels(screenshot, region: lowerDown)
        else { return XCTFail("couldn't read \(besideTheOrb) or \(lowerDown) from the screenshot") }
        for (name, pixels) in [("beside-the-orb", beside), ("lower-down", lower)] {
            let shot: XCTAttachment = XCTAttachment(image: pixels.image)
            shot.name = name
            shot.lifetime = XCTAttachment.Lifetime.keepAlways
            add(shot)
        }
        let besideShare = beside.contentShare(), lowerShare = lower.contentShare()
        XCTAssertGreaterThan(lowerShare, 0.02, "no text lower in the transcript to compare with: \(lowerDown)")
        XCTAssertLessThan(
            besideShare, lowerShare * 0.1,
            "text shows beside the orb: \(besideShare) of \(besideTheOrb) against \(lowerShare) lower down"
        )
    }
}
