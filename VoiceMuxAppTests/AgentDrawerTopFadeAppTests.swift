import UIKit
import XCTest
@testable import VoiceMux

/// The agent drawer's text scrolls up under the orb row, which floats over it with nothing behind, but stays clear
/// beside the orb and the Stop X and fades in below their row (was AgentDrawerTopFadeUITests).
@MainActor
final class AgentDrawerTopFadeAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AgentAppLaunch.tearDown() }
    }

    /// With the keyboard up and the transcript swiped to its foot, its text runs under the orb row, but none of it
    /// shows beside the orb and the Stop X, while lower down it shows plainly.
    func testNoTextShowsBesideTheOrbAndStop() {
        Sched2.watchKeyboard()
        AgentAppLaunch.launch(
            script: "review-approval-after-messages", recordControl: true,
            environment: ["VOICEMUX_UI_TEST_THEME": "dracula"]
        )
        XCTAssertNotNil(Sched2.button("agent.dock", timeout: 5))
        Sched2.openDrawer()
        XCTAssertNotNil(Sched2.textView("agent.composer.field", timeout: 5))
        Sched2.tapToFocus("agent.composer.field")
        XCTAssertTrue(Sched2.waitForKeyboard(), "the composer's keyboard didn't come up")
        guard let swiped = AXDriver.waitForSettled("agent.transcript", timeout: 3),
              let window = AppHarness.root else {
            return XCTFail("no transcript")
        }
        for _ in 0..<2 { swipeUp(on: swiped, in: window) }
        AppHarness.spin(timeout: 2)

        XCTAssertNotNil(Sched2.button("agent.drawer.voice"), "no orb")
        guard let drawer = AXDriver.waitForSettled("agent.drawer", timeout: 3)?.accessibilityFrame,
              let orb = AXDriver.waitForSettled("agent.drawer.voice", timeout: 3)?.accessibilityFrame,
              let transcript = AXDriver.waitForSettled("agent.transcript", timeout: 3) else {
            return XCTFail("no drawer, orb or transcript")
        }
        let stop = AXDriver.find("agent.drawer.stop").flatMap { _ in
            AXDriver.waitForSettled("agent.drawer.stop", timeout: 3)
        }
        if let stop { XCTAssertTrue(Sched2.isButton(stop), "the Stop X isn't a button") }
        let left = drawer.minX + 16
        let width = (stop?.accessibilityFrame.minX ?? orb.minX) - 16 - left
        let besideTheOrb = CGRect(x: left, y: drawer.minY + 32, width: width, height: orb.maxY - drawer.minY - 32)
        let shownTranscript = shown(transcript, in: window)
        let lowerDown = CGRect(x: left, y: shownTranscript.midY, width: width, height: besideTheOrb.height)

        guard let screenshot = AppHarness.screenshot(),
              let besidePixels = ScreenshotPixels(screenshot, region: besideTheOrb),
              let lowerPixels = ScreenshotPixels(screenshot, region: lowerDown) else {
            return XCTFail("couldn't read \(besideTheOrb) or \(lowerDown) from the screenshot")
        }
        for (name, pixels) in [("beside-the-orb", besidePixels), ("lower-down", lowerPixels)] {
            let shot = XCTAttachment(image: pixels.image)
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        let beside = besidePixels.contentShare(), lower = lowerPixels.contentShare()
        XCTAssertGreaterThan(lower, 0.02, "no text lower in the transcript to compare with: \(lowerDown)")
        XCTAssertLessThan(
            beside, lower * 0.1, "text shows beside the orb: \(beside) of \(besideTheOrb) against \(lower) lower down"
        )
    }

    /// A swipe up across the shown part of the transcript, as XCUITest's `swipeUp`: quick, through its middle.
    private func swipeUp(on transcript: NSObject, in window: UIWindow) {
        let area = shown(transcript, in: window)
        TouchDriver.drag(
            from: CGPoint(x: area.midX, y: area.minY + area.height * 0.8),
            to: CGPoint(x: area.midX, y: area.minY + area.height * 0.2), steps: 6, stepDelay: 0.01
        )
        AppHarness.spin(timeout: 0.5)
    }

    /// The part of the transcript on screen above the composer: its element spans the whole scrolled content.
    private func shown(_ transcript: NSObject, in window: UIWindow) -> CGRect {
        var area = transcript.accessibilityFrame.intersection(window.bounds)
        if let composer = AXDriver.waitForSettled("agent.composer.field", timeout: 3)?.accessibilityFrame,
           composer.minY > area.minY {
            area.size.height = min(area.height, composer.minY - area.minY)
        }
        return area
    }
}
