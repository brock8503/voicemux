import UIKit
import XCTest
@testable import VoiceMux

/// L199: an approval in a window not on screen outlines the voice screen's own navigation button while the voice
/// screen covers the terminal's, never the hidden one (was two of AgentVoiceWindowOutlineUITests).
@MainActor
final class AgentVoiceWindowOutlineAppTests: XCTestCase {
    /// `window-0` with panes %0 and %1 on screen, and `3:logs` with pane %4 behind it.
    private static let windows =
        #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":3,"name":"logs","panes":[4]}]"#

    override func tearDown() async throws {
        await MainActor.run { AgentAppLaunch.tearDown() }
    }

    /// The voice sheet owns the location row at full height. After the drag, the drawer has no row of
    /// its own and the terminal's button above it must accept touches again.
    func testOnlyOneLocationRowShowsAtEachHeight() {
        var options = AgentAppLaunch.Options()
        options.controlReplies = ["readPane": ["pane": "%0", "text": "GET /health 200", "truncated": false]]
        AgentAppLaunch.launch(script: "voice-captions", recordControl: true, options: options)
        guard let orb = AXDriver.waitForSettled("agent.dock.voice", timeout: 5) else {
            return XCTFail("no voice button")
        }
        XCTAssertTrue(orb.accessibilityTraits.contains(.button))
        XCTAssertTrue(TouchDriver.tap("agent.dock.voice"))
        guard let sheet = AXDriver.waitForSettled("agent.voice", timeout: 3), let window = AppHarness.root else {
            return XCTFail("no voice sheet")
        }
        AppHarness.waitForTransitions()
        let voice = "agent.voice.navigation"
        let terminal = "terminal.navigation"
        XCTAssertTrue(AppHarness.spin(timeout: 3) { self.hasHittableButton(voice) }, "no tappable voice row")
        // Check every copy: a hidden accessibility host must not mask a second, reachable button.
        XCTAssertTrue(AppHarness.spin(timeout: 3) { !self.hasHittableButton(terminal) }, "both rows are tappable")

        let top = sheet.accessibilityFrame
        TouchDriver.drag(
            from: CGPoint(x: top.midX, y: top.minY + 6), to: CGPoint(x: top.midX, y: window.bounds.height * 0.6),
            hold: 0.1, steps: 12, stepDelay: 0.01
        )
        XCTAssertNotNil(AXDriver.waitForSettled("agent.drawer", timeout: 4), "the swipe didn't reach the drawer")
        AppHarness.waitForTransitions()
        XCTAssertTrue(AXDriver.waitForAbsence(voice, timeout: 3), "the voice row stayed with the drawer")
        XCTAssertTrue(AppHarness.spin(timeout: 3) { self.hasHittableButton(terminal) }, "no tappable terminal row")
        // An accessibility hit can still resolve to a transparent row. Prove the button takes a real touch
        // above the drawer, without first docking it to expose the terminal.
        let menu = "terminal.navigation.menu"
        XCTAssertNil(AXDriver.find(menu))
        XCTAssertTrue(TouchDriver.tap(terminal))
        XCTAssertNotNil(AXDriver.waitFor(menu, timeout: 3), "the terminal row didn't open its menu")
        XCTAssertNotNil(AXDriver.find("agent.drawer"), "the tap docked the drawer")
    }

    private func hasHittableButton(_ key: String) -> Bool {
        AXDriver.findAll { $0 == key }.contains { element in
            element.accessibilityTraits.contains(.button) && AXDriver.isHittable(element)
        }
    }

    func testAnApprovalInAnotherWindowMarksTheVoiceScreensButton() {
        launch()
        AgentAppLaunch.startDocked()
        XCTAssertNotNil(AXDriver.waitFor("agent.highlight", timeout: 8), "the windows button isn't outlined")
        XCTAssertTrue(AXDriver.tap("agent.dock.voice"), "no voice button")
        XCTAssertNotNil(AXDriver.waitFor("agent.voice", timeout: 5), "no voice screen")

        expectOneOutline(on: "agent.voice.navigation")
    }

    /// Swiped up from the drawer, where the terminal's row shows the outline, to the voice screen: the outline
    /// moves to the voice screen's row with it, and is never on both.
    func testTheOutlineMovesToTheVoiceScreenAsTheDrawerIsSwipedUp() {
        launch()
        AgentAppLaunch.openDrawer()
        XCTAssertNotNil(AXDriver.waitFor("agent.highlight", timeout: 8), "the windows button isn't outlined")
        expectOneOutline(on: "terminal.navigation")

        guard let drawer = AXDriver.find("agent.drawer"), let window = AppHarness.root else {
            return XCTFail("no drawer")
        }
        let top = drawer.accessibilityFrame
        TouchDriver.drag(
            from: CGPoint(x: top.midX, y: top.minY + 6), to: CGPoint(x: top.midX, y: window.bounds.height * 0.05),
            steps: 12, stepDelay: 0.01
        )
        XCTAssertNotNil(AXDriver.waitFor("agent.voice", timeout: 4), "the swipe didn't reach voice")
        AppHarness.spin(timeout: 1)

        expectOneOutline(on: "agent.voice.navigation")
    }

    private func launch() {
        var options = AgentAppLaunch.Options()
        options.tmuxWindows = Self.windows
        AgentAppLaunch.launch(script: "close-other-window-approval", recordControl: true, options: options)
    }

    /// Exactly one outline, on `button`, labelled "needs approval": the hidden row's never shows with it.
    private func expectOneOutline(on button: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let target = AXDriver.waitFor(button, timeout: 3) else {
            return XCTFail("\(button) isn't on screen", file: file, line: line)
        }
        let outlines = { AXDriver.findAll { $0 == "agent.highlight" }.filter { !$0.accessibilityFrame.isEmpty } }
        // The other row's outline goes as its row fades.
        let one = AppHarness.spin(timeout: 3) { Self.distinct(outlines()).count == 1 }
        let frames = Self.distinct(outlines())
        XCTAssertTrue(one, "\(frames.count) outlines: \(frames)", file: file, line: line)
        guard let outline = outlines().first else { return }
        let frame = outline.accessibilityFrame
        // The two rows' buttons sit about 20 pt apart, so the outline's middle must be in this one.
        XCTAssertTrue(
            target.accessibilityFrame.contains(CGPoint(x: frame.midX, y: frame.midY)),
            "the outline \(frame) isn't on \(button) \(target.accessibilityFrame)", file: file, line: line
        )
        if button.hasPrefix("agent.voice"), let sheet = AXDriver.find("agent.voice") {
            XCTAssertGreaterThanOrEqual(
                frame.minY, sheet.accessibilityFrame.minY, "the outline is above the sheet", file: file, line: line
            )
        }
        XCTAssertEqual(outline.accessibilityLabel, "needs approval", file: file, line: line)
    }

    /// An element can show twice in the tree (the view and its accessibility node), so count frames once each.
    private static func distinct(_ elements: [NSObject]) -> [CGRect] {
        elements.map(\.accessibilityFrame).reduce(into: []) { frames, frame in
            let same = { (other: CGRect) in
                other.insetBy(dx: -1, dy: -1).contains(frame) && frame.insetBy(dx: -1, dy: -1).contains(other)
            }
            if !frames.contains(where: same) { frames.append(frame) }
        }
    }
}
