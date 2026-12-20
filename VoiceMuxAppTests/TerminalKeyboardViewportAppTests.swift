import UIKit
import XCTest
@testable import VoiceMux

/// The terminal's viewport as the keyboard and the composer come and go (was VoiceMuxAppUITests' tests of the same):
/// the composer covers the terminal's foot rather than resize it, the terminal's own keyboard goes to the cursor,
/// the composer keeps a scrolled-up place, and ↓ during a fling goes to the bottom. On the simulated tmux, in process.
@MainActor
final class TerminalKeyboardViewportAppTests: XCTestCase {
    override func setUp() async throws {
        await MainActor.run { KeyboardAppProbe.install() }
    }

    override func tearDown() async throws {
        await MainActor.run {
            AppHarness.root?.endEditing(true)
            AppHarness.tearDown()
        }
    }

    func testComposerClosesWithKeyboardDownAndRestoresViewport() {
        AppHarness.launchSeededSimulatorTerminal()
        AppHarness.root?.endEditing(true)
        XCTAssertTrue(KeyboardAppProbe.waitForUp(false, timeout: 3), "the keyboard is up before the composer")
        guard let hidden = continuity(owner: "none") else { return }

        ComposerAppSteps.open()
        XCTAssertTrue(KeyboardAppProbe.waitForUp(false, timeout: 3), "the composer opened with the keyboard")
        guard let hiddenOpen = continuity(owner: "none") else { return }
        // The composer covers the terminal's foot rather than shrink it, so tmux's rows don't change.
        XCTAssertEqual(hiddenOpen["effectiveViewport"], hidden["effectiveViewport"])
        XCTAssertNotEqual(hiddenOpen["bottomChrome"], hidden["bottomChrome"])
        ComposerAppSteps.close()
        XCTAssertEqual(continuity(owner: "none")?["effectiveViewport"], hidden["effectiveViewport"])

        guard let screen = AXDriver.waitForSettled("terminal.screen", timeout: 5)?.accessibilityFrame else {
            return XCTFail("no terminal screen")
        }
        TouchDriver.tap(at: CGPoint(x: screen.midX, y: screen.midY))
        XCTAssertTrue(KeyboardAppProbe.waitForUp(timeout: 5), "the terminal's keyboard didn't come up")
        let keyboardFrame = KeyboardAppProbe.frame
        guard let initial = continuity(owner: "terminal") else { return }

        XCTAssertTrue(TouchDriver.tap("terminal.composer.toggle"))
        XCTAssertNotNil(AXDriver.waitFor(ComposerAppSteps.field, timeout: 3), "the composer didn't open")
        XCTAssertTrue(KeyboardAppProbe.waitForUp(timeout: 3), "the keyboard went with the handover")
        guard let composer = continuity(owner: "composer") else { return }
        XCTAssertEqual(composer["willHide"], initial["willHide"], "the handover hid the keyboard")
        XCTAssertEqual(KeyboardAppProbe.frame, keyboardFrame, "the handover moved the keyboard")
        XCTAssertEqual(
            composer["effectiveViewport"], initial["effectiveViewport"],
            "opening the composer must cover the terminal viewport, not resize it: \(initial) -> \(composer)"
        )
        ComposerAppSteps.type("Keep this draft")
        XCTAssertEqual(ComposerAppSteps.text, "Keep this draft")

        // The grabber hides the keyboard before it closes, so the composer closes with the keyboard down.
        ComposerAppSteps.close()
        XCTAssertTrue(KeyboardAppProbe.waitForUp(false, timeout: 3, stableFor: 0.75),
                      "the keyboard came back after the composer closed")
        XCTAssertEqual(continuity(owner: "none")?["effectiveViewport"], hidden["effectiveViewport"])

        ComposerAppSteps.open()
        XCTAssertTrue(KeyboardAppProbe.waitForUp(false, timeout: 3), "the composer reopened with the keyboard")
        XCTAssertEqual(ComposerAppSteps.text, "Keep this draft")
        XCTAssertEqual(continuity(owner: "none")?["effectiveViewport"], hiddenOpen["effectiveViewport"])
        ComposerAppSteps.close()
        XCTAssertTrue(KeyboardAppProbe.waitForUp(false, timeout: 3, stableFor: 0.75),
                      "the keyboard came back after the second close")
        XCTAssertEqual(continuity(owner: "none")?["effectiveViewport"], hidden["effectiveViewport"])
    }

    /// Scrolled up, bringing the keyboard up takes the pane back to its cursor, and it stays there.
    func testShowingTheKeyboardWhileScrolledUpGoesToTheCursor() {
        guard launchScrolledUpPane() else { return }
        AppHarness.spin(timeout: 1)
        XCTAssertNotNil(AXDriver.find("terminal.scrollToBottom"), "the pane didn't stay scrolled up")
        KeyboardAppProbe.show()
        XCTAssertTrue(AXDriver.waitForAbsence("terminal.scrollToBottom", timeout: 2), "the pane stayed scrolled up")
        AppHarness.spin(timeout: 1)
        XCTAssertNil(AXDriver.find("terminal.scrollToBottom"), "the pane went back up after the keyboard rose")
    }

    /// Scrolled up, opening the composer (and its keyboard coming up) keeps the pane where it is.
    func testOpeningTheComposerWhileScrolledUpKeepsThePlace() {
        guard launchScrolledUpPane(["VOICEMUX_UI_TEST_SCROLL_POSITION": "1"]) else { return }
        let before = swipeIntoHistory()
        XCTAssertGreaterThan(Self.rowsAbove(before), 0, before ?? "no position")

        ComposerAppSteps.open()
        AppHarness.spin(timeout: 1)
        XCTAssertEqual(position(), before, "opening the composer moved the pane")
        ComposerAppSteps.focus()
        AppHarness.spin(timeout: 2)
        XCTAssertEqual(position(), before, "the composer's keyboard moved the pane")
        XCTAssertNotNil(AXDriver.find("terminal.scrollToBottom"), "the pane isn't scrolled up with the keyboard up")
    }

    /// With the terminal's keyboard up, scrolling up and then opening the composer (the keyboard handed over to it)
    /// keeps the pane where it is too.
    func testOpeningTheComposerWithTheKeyboardUpWhileScrolledUpKeepsThePlace() {
        guard launchScrolledUpPane(["VOICEMUX_UI_TEST_SCROLL_POSITION": "1"]) else { return }
        KeyboardAppProbe.show()
        XCTAssertTrue(AXDriver.waitForAbsence("terminal.scrollToBottom", timeout: 3),
            "the keyboard didn't go to the cursor")
        slowSwipeDown()
        XCTAssertNotNil(
            AXDriver.waitFor("terminal.scrollToBottom", timeout: 5),
                "scrolling up with the keyboard up showed no button"
        )
        AppHarness.spin(timeout: 1)
        let before = position()
        XCTAssertNotNil(before, "no scroll position")

        ComposerAppSteps.open()
        XCTAssertTrue(KeyboardAppProbe.waitForUp(timeout: 5), "the keyboard went away")
        AppHarness.spin(timeout: 2)
        XCTAssertEqual(position(), before, "opening the composer moved the pane")
        XCTAssertNotNil(AXDriver.find("terminal.scrollToBottom"), "the pane isn't scrolled up with the composer open")
    }

    /// A tap on ↓ while a fling is still coasting takes the pane to its bottom: one tap.
    func testScrollToBottomTapDuringAFlingGoesToTheBottom() {
        guard launchScrolledUpPane(),
              let button = AXDriver.waitForSettled("terminal.scrollToBottom", timeout: 3)?.accessibilityFrame,
              let frame = AXDriver.find("terminal.screen")?.accessibilityFrame
        else { return XCTFail("no button or screen") }
        let start = CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.25)
        FingerAppDriver.fling(from: start, to: CGPoint(x: start.x, y: start.y + 300), duration: 0.1)
        TouchDriver.tap(at: CGPoint(x: button.midX, y: button.midY))
        XCTAssertTrue(AXDriver.waitForAbsence("terminal.scrollToBottom", timeout: 2),
            "the pane did not go to the bottom")
    }

    // MARK: Helpers

    /// A pane with 2,000 lines of history, the keyboard down, scrolled up so ↓ shows.
    private func launchScrolledUpPane(_ environment: [String: String] = [:]) -> Bool {
        AppHarness.launchSeededSimulatorTerminal(environment.merging([
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#,
            "VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES": "2000"
        ]) { old, _ in old })
        AppHarness.root?.endEditing(true)
        KeyboardAppProbe.waitForUp(false, timeout: 3)
        XCTAssertNotNil(AXDriver.waitFor("terminal.screen", timeout: 10), "no terminal screen")
        AppHarness.spin(timeout: 3)
        slowSwipeDown()
        let shown = AXDriver.waitFor("terminal.scrollToBottom", timeout: 5) != nil
        XCTAssertTrue(shown, "scrolling up did not show the button")
        if shown { LayoutAppProbe.assertTrait("terminal.scrollToBottom", .button, "a button") }
        return shown
    }

    /// XCUITest's slow swipe down: a drag down the middle of the terminal.
    private func slowSwipeDown() {
        guard let frame = AXDriver.waitForSettled("terminal.screen", timeout: 5)?.accessibilityFrame else { return }
        TouchDriver.drag(
            from: CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.3),
            to: CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.7), steps: 30, stepDelay: 0.02
        )
    }

    /// Swipes until `terminal.scroll.position` shows rows above the bottom (at most five), and returns it.
    private func swipeIntoHistory() -> String? {
        var value: String?
        for _ in 0..<5 {
            slowSwipeDown()
            AppHarness.spin(timeout: 1)
            value = position()
            if Self.rowsAbove(value) > 0 { break }
        }
        return value
    }

    private func position() -> String? { AXDriver.find("terminal.scroll.position")?.accessibilityValue }

    private static func rowsAbove(_ position: String?) -> Int {
        position?.split(separator: "/").first.flatMap { Int($0) } ?? 0
    }

    /// `terminal.keyboard.continuity`'s fields once `owner` holds it and no transition is under way, within 3 s.
    private func continuity(owner: String, line: UInt = #line) -> [String: String]? {
        var fields: [String: String] = [:]
        let found = AppHarness.spin(timeout: 3) {
            fields = parseProbePairs(AXDriver.find("terminal.keyboard.continuity")?.accessibilityValue ?? "")
            return fields["owner"] == owner && fields["transitionActive"] == "false"
                && fields["awaitingSystemKeyboard"] == "false"
        }
        if !found { XCTFail("timed out waiting for keyboard owner \(owner): \(fields)", line: line) }
        return found ? fields : nil
    }
}
