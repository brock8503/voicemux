import UIKit
import XCTest
@testable import VoiceMux

/// The user's rule for the drawer (2026-12-17): the transcript, text and icons alike, is gone before it reaches the
/// grabber's drag area. Nothing of a row draws in, beside or above the drag area while the history scrolls (was
/// AgentDrawerDragAreaUITests).
@MainActor
final class AgentDrawerDragAreaAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AgentAppLaunch.tearDown() }
    }

    func testTheTranscriptStartsBelowTheDragAreaInDracula() { checkDragArea(theme: "dracula") }

    func testTheTranscriptStartsBelowTheDragAreaInLatte() { checkDragArea(theme: "latte") }

    private func checkDragArea(theme: String) {
        var environment: [String: String] = [:]
        if theme == "latte" {
            environment["VOICEMUX_UI_TEST_TMUX_OPTIONS"] = #"{"@voicemux-theme":"latte"}"#
        }
        AgentAppLaunch.launch(
            script: "review-approval-after-messages", recordControl: true, environment: environment
        )
        XCTAssertNotNil(Sched2.button("agent.dock", timeout: 5))
        Sched2.openDrawer()
        guard AXDriver.waitForSettled("agent.transcript", timeout: 3) != nil,
              let sheet = AXDriver.waitForSettled("agent.drawer", timeout: 3)?.accessibilityFrame,
              let shown = transcriptScrollFrame(in: sheet) else {
            return XCTFail("no transcript")
        }
        guard AppHarness.spin(timeout: 3, until: { self.grabberFrame() != nil }) else {
            return XCTFail("no sheet grabber")
        }
        // Part way up the history, so rows sit right under the grabber.
        TouchDriver.drag(
            from: CGPoint(x: shown.minX + shown.width * 0.3, y: shown.minY + shown.height * 0.6),
            to: CGPoint(x: shown.minX + shown.width * 0.3, y: shown.minY + shown.height * 0.42), hold: 0.05, steps: 6
        )
        AppHarness.spin(timeout: 1.5)

        guard let grabber = grabberFrame(),
              let drawer = AXDriver.find("agent.drawer")?.accessibilityFrame,
              let top = transcriptScrollFrame(in: drawer) else {
            return XCTFail("the drawer went")
        }
        XCTAssertGreaterThanOrEqual(
            top.minY, grabber.maxY - 0.5, "the transcript \(top) starts inside the drag area \(grabber)"
        )
        // Beside the grabber, clear of the sheet's rounded corner and its rim.
        let besideTheGrabber = CGRect(
            x: drawer.minX + 40, y: drawer.minY + 3,
            width: grabber.minX - 4 - drawer.minX - 40, height: grabber.maxY - drawer.minY - 3
        )
        guard let screenshot = AppHarness.screenshot(),
              let pixels = ScreenshotPixels(screenshot, region: besideTheGrabber) else {
            return XCTFail("couldn't read \(besideTheGrabber) from the screenshot")
        }
        let shot = XCTAttachment(image: pixels.image)
        shot.name = "\(theme)-beside-the-grabber"
        shot.lifetime = .keepAlways
        add(shot)
        AppHarness.attachScreenshot("\(theme)-drawer", to: self)
        XCTAssertNil(pixels.ink(tolerance: 24), "a row draws beside the grabber in \(besideTheGrabber)")
    }

    /// The transcript's scroll view as shown, as XCUITest frames it: the scroll view that carries its identifier,
    /// within the drawer. Its accessibility node can span the whole scrolled content instead.
    private func transcriptScrollFrame(in drawer: CGRect) -> CGRect? {
        var found: CGRect?
        func walk(_ view: UIView) {
            if found == nil, let scroll = view as? UIScrollView, !scroll.isHidden,
               scroll.accessibilityIdentifier == "agent.transcript" {
                let frame = scroll.convert(scroll.bounds, to: nil)
                if frame.intersects(drawer) { found = frame }
            }
            view.subviews.forEach(walk)
        }
        AppHarness.root?.windowScene?.windows.filter { !$0.isHidden }.forEach(walk)
        return found
    }

    /// Match the same labelled button as XCUI, not a similarly named view in another window.
    private func grabberFrame() -> CGRect? {
        AXDriver.findAllByLabel { $0 == "Sheet Grabber" }
            .first { $0.accessibilityTraits.contains(.button) }?.accessibilityFrame
    }
}
