import UIKit
import XCTest
@testable import VoiceMux

/// Swiping the drawer up to the voice screen's height shows the sheet's own location row (the breadcrumbs and the
/// navigation button) the first time, with or without an agent set up, as the terminal's own row fades out (was
/// AgentSheetLocationRowUITests).
@MainActor
final class AgentSheetLocationRowAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AgentAppLaunch.tearDown() }
    }

    func testTheFirstSwipeUpShowsTheSheetsLocationRow() {
        AgentAppLaunch.launch(script: "live-on-start")
        openDrawer()
        swipeTheDrawerUpAndExpectTheRow()
    }

    /// Voice coming up only after the sheet has settled at full height, as when the microphone's answer is slow
    /// on a phone: the row still shows, though the sheet doesn't move again.
    func testTheRowShowsWhenVoiceComesUpAfterTheSheetSettles() {
        AgentAppLaunch.launch(
            script: "live-on-start", environment: ["VOICEMUX_UI_TEST_MIC_PERMISSION_DELAY_MS": "2500"]
        )
        openDrawer()
        swipeTheDrawerUpAndExpectTheRow(voiceTimeout: 8)
    }

    /// The user's case: no agent, so the drawer comes up with the set-up hint and voice can't start.
    func testTheFirstSwipeUpShowsTheRowWithoutAnAgent() {
        AppHarness.launchSeededSimulatorTerminal()
        XCTAssertNotNil(Sched2.button("agent.dock", timeout: 5))
        XCTAssertTrue(TouchDriver.tap("agent.dock"), "no agent bar")
        XCTAssertNotNil(AXDriver.waitFor("agent.drawer", timeout: 3), "no drawer")
        swipeTheDrawerUpAndExpectTheRow()
    }

    /// The row sits clear of the sheet's grabber, about 12 pt below it, as the terminal's row sits below the
    /// status bar. The system grabber is 5 pt tall, 5 pt below the sheet's top.
    func testTheRowSitsClearOfTheGrabber() {
        AgentAppLaunch.launch(script: "live-on-start")
        openDrawer()
        swipeTheDrawerUpAndExpectTheRow()
        guard let sheet = AXDriver.waitForSettled("agent.voice", timeout: 3)?.accessibilityFrame,
              let title = AXDriver.waitForSettled("agent.voice.navigation.title", timeout: 3) else {
            return XCTFail("no voice screen or row")
        }
        XCTAssertTrue(title.accessibilityTraits.contains(.button))
        let row = title.accessibilityFrame
        AppHarness.attachScreenshot("sheet-row-gap", to: self)

        let gap = row.minY - (sheet.minY + 10)
        XCTAssertEqual(gap, 12, accuracy: 2, "the row is \(gap) pt below the grabber; sheet \(sheet), row \(row)")
    }

    private func openDrawer() {
        XCTAssertNotNil(Sched2.button("agent.dock", timeout: 5))
        Sched2.openDrawer()
    }

    private func swipeTheDrawerUpAndExpectTheRow(voiceTimeout: TimeInterval = 4, line: UInt = #line) {
        XCTAssertTrue(AppHarness.waitForTransitions(), line: line)
        guard let drawer = AXDriver.waitForSettled("agent.drawer", timeout: 3), let window = AppHarness.root else {
            return XCTFail("no drawer to drag", line: line)
        }
        let top = drawer.accessibilityFrame
        TouchDriver.drag(
            from: CGPoint(x: top.midX, y: top.minY + 6), to: CGPoint(x: top.midX, y: window.bounds.height * 0.05),
            hold: 0.1, steps: 12, stepDelay: 0.01
        )
        XCTAssertNotNil(
            AXDriver.waitFor("agent.voice", timeout: voiceTimeout), "the swipe didn't reach voice", line: line
        )
        AppHarness.spin(timeout: 1)

        for key in ["agent.voice.navigation.title.session", "agent.voice.navigation"] {
            guard let button = AXDriver.waitFor(key, timeout: 3) else {
                XCTFail("\(key) isn't on the voice screen after the first swipe up", line: line)
                continue
            }
            XCTAssertTrue(button.accessibilityTraits.contains(.button), "\(key) isn't a button", line: line)
            let hittable = AppHarness.spin(timeout: 1) { AXDriver.isHittable(button) }
            XCTAssertTrue(hittable, "\(key) can't be tapped: \(button.accessibilityFrame)", line: line)
        }
    }
}
