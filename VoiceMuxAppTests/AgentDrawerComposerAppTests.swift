import UIKit
import XCTest
@testable import VoiceMux

/// The agent drawer's composer: typing and sending, its keyboard against the terminal's
/// and the compose bar's, and Send with no agent set up (was part of AgentUITests).
@MainActor
final class AgentDrawerComposerAppTests: XCTestCase {
    private let field = "agent.composer.field"

    override func setUp() async throws {
        await MainActor.run { Sched2.watchKeyboard() }
    }

    override func tearDown() async throws {
        await MainActor.run { AgentAppLaunch.tearDown() }
    }

    private var text: String? { AXDriver.textInput(field).flatMap { ($0 as? UITextView)?.text } }

    private func sendIsEnabled() -> Bool {
        guard let send = Sched2.button("agent.composer.send") else { return false }
        return AXDriver.isEnabled(send)
    }

    /// The point a tenth of the way down the terminal's screen, as the UI tests' tap at (0.5, 0.1).
    private func terminalPoint() -> CGPoint? {
        guard let screen = AXDriver.waitForSettled("terminal.screen", timeout: 3)?.accessibilityFrame else {
            return nil
        }
        return CGPoint(x: screen.midX, y: screen.minY + screen.height * 0.1)
    }

    /// Types to the agent from Home's Ask bar.
    func testAgentOpensSessionFromHome() {
        // The seeded server's session attaches once opened.
        AgentAppLaunch.launch(
            script: "open-session-from-home", opensTerminal: false,
            environment: ["VOICEMUX_UI_TEST_INPUT_READY": "1"]
        )
        XCTAssertNotNil(Sched2.button("agent.ask-bar.text", timeout: 5))
        XCTAssertTrue(TouchDriver.tap("agent.ask-bar.text"))
        XCTAssertNotNil(Sched2.textView(field))
        // Generous caps: opening the session and docking the conversation have taken seconds on a busy runner.
        XCTAssertTrue(Sched2.waitForKeyboardFocus(field, true, timeout: 5), "the composer didn't take the keyboard")
        Sched2.typeKeys("open my ui-test session")
        XCTAssertNotNil(Sched2.button("agent.composer.send"))
        XCTAssertTrue(TouchDriver.tap("agent.composer.send"))
        XCTAssertNotNil(AXDriver.waitFor("terminal.screen", timeout: 15), "the session didn't open")
        XCTAssertNotNil(Sched2.button("agent.dock", timeout: 8), "the conversation didn't dock in the terminal")
        XCTAssertTrue(AXDriver.waitForAbsence("agent.drawer", timeout: 3), "the drawer stayed up over the terminal")
    }

    /// Once the conversation is no longer live the composer still takes text, to send in the next one.
    func testComposerStaysUsableWhenNotLive() {
        AgentAppLaunch.launch(script: "fail-on-text")
        Sched2.openDrawer()
        XCTAssertNotNil(Sched2.textView(field))
        Sched2.tapToFocus(field)
        Sched2.typeKeys("boom")
        XCTAssertTrue(TouchDriver.tap("agent.composer.send"))
        let ended = AppHarness.spin(timeout: 3) { AXDriver.find("agent.drawer.voice")?.accessibilityValue == "ended" }
        XCTAssertTrue(ended, "the orb says \(AXDriver.find("agent.drawer.voice")?.accessibilityValue ?? "nothing")")
        XCTAssertNotNil(Sched2.button("agent.drawer.voice"))

        guard let view = Sched2.textView(field) else { return }
        XCTAssertTrue(view.isEditable && view.isUserInteractionEnabled, "the composer is off")
        guard let element = AXDriver.find(field) else { return XCTFail("no composer") }
        XCTAssertTrue(AXDriver.isEnabled(element), "the composer is off")
        Sched2.tapToFocus(field)
        XCTAssertTrue(Sched2.waitForKeyboard(), "no keyboard")
        Sched2.typeKeys("next")
        XCTAssertEqual(text, "next")
        XCTAssertTrue(sendIsEnabled())
    }

    /// With no agent set up, Send says why it can't send, and the typed text stays.
    func testDrawerSendWithNoAgentSaysSetUpAndKeepsTheText() {
        AppHarness.launch(AppHarness.seededServerEnvironment)
        XCTAssertNotNil(Sched2.button("agent.ask-bar.text", timeout: 5))
        XCTAssertTrue(TouchDriver.tap("agent.ask-bar.text"))
        XCTAssertNotNil(Sched2.textView(field))
        Sched2.tapToFocus(field)
        Sched2.typeKeys("hello")
        XCTAssertTrue(TouchDriver.tap("agent.composer.send"))

        // The cue sits on the banner's button, which reports a value to the tests; it stays up about a second.
        let cue = "Send needs the agent set up"
        let pointed = AppHarness.spin(timeout: 3) { AXDriver.find("agent.setup.open")?.accessibilityValue == cue }
        XCTAssertTrue(pointed, "Send didn't point at the banner")
        XCTAssertNotNil(Sched2.button("agent.setup.open", timeout: 0))
        XCTAssertNotNil(AXDriver.find("agent.setup"), "the set-up banner went")
        XCTAssertNil(AXDriver.find("agent.drawer.status"), "the drawer said it twice")
        XCTAssertEqual(text, "hello", "the typed text went")

        let cleared = AppHarness.spin(timeout: 8) { AXDriver.find("agent.setup.open")?.accessibilityValue != cue }
        XCTAssertTrue(cleared, "the cue never cleared")
    }

    /// The compose bar's keyboard would lift the drawer over the terminal, so the drawer coming up takes it.
    func testDrawerTakesTheKeyboardFromTheComposeBar() {
        AgentAppLaunch.launch(script: "live-on-start")
        Sched2.startDocked()
        XCTAssertNotNil(Sched2.button("agent.dock"))
        XCTAssertNotNil(Sched2.button("terminal.composer.toggle"))
        XCTAssertTrue(TouchDriver.tap("terminal.composer.toggle"))
        let composeField = "terminal.composer.field"
        XCTAssertNotNil(Sched2.textView(composeField))
        XCTAssertTrue(TouchDriver.tap(composeField))
        XCTAssertTrue(Sched2.waitForKeyboardFocus(composeField, true), "the compose bar didn't take the keyboard")

        XCTAssertNotNil(Sched2.button("agent.dock"))
        XCTAssertTrue(TouchDriver.tap("agent.dock"))
        XCTAssertNotNil(AXDriver.waitFor("agent.drawer", timeout: 3))
        // The compose bar is hidden under the drawer, out of VoiceOver's reach, so the keyboard's owner says
        // whether it let go.
        XCTAssertTrue(
            AXDriver.waitForAbsence(composeField, timeout: 3), "the compose bar is reachable under the drawer"
        )
        let released = AppHarness.spin(timeout: 3) { Sched2.continuity.hasPrefix("owner=none;") }
        XCTAssertTrue(released, "the compose bar kept the keyboard under the drawer: \(Sched2.continuity)")
        XCTAssertTrue(Sched2.waitForTerminalFirstResponder(false))
    }

    /// The on-screen keyboard's Return adds a line rather than sending; the send button sends the whole text
    /// and empties the field.
    func testOnScreenReturnAddsLineAndSendButtonSends() {
        AgentAppLaunch.launch(script: "echo")
        Sched2.openDrawer()
        XCTAssertNotNil(Sched2.textView(field))
        Sched2.tapToFocus(field)
        Sched2.typeKeys("first\nsecond")
        XCTAssertEqual(text, "first\nsecond")
        let log = { AXDriver.find("agent.debug.transport")?.accessibilityValue ?? "" }
        XCTAssertFalse(log().contains("send("), "Return sent: \(log())")

        XCTAssertNotNil(Sched2.button("agent.composer.send"))
        XCTAssertTrue(TouchDriver.tap("agent.composer.send"))
        XCTAssertTrue(
            AppHarness.spin(timeout: 3) { log().contains("send(first\nsecond)") }, "log: \(log())"
        )
        XCTAssertTrue(AppHarness.spin(timeout: 3) { self.text?.isEmpty == true }, "field: \(text ?? "nil")")
        XCTAssertNotNil(AXDriver.waitFor("agent.bubble.local-user-1", timeout: 3), "no bubble for what was sent")
    }

    /// At the medium detent the terminal above the drawer still takes touches. A tap there gives the terminal
    /// the keyboard and docks the drawer, so the keyboard never lifts the drawer over the terminal. The
    /// composer's own keyboard stays its own: the terminal doesn't take it back.
    func testTerminalStaysInteractiveBehindMediumDetent() {
        AgentAppLaunch.launch(script: "live-on-start")
        Sched2.openDrawer()
        XCTAssertNotNil(Sched2.textView(field))
        XCTAssertTrue(Sched2.waitForTerminalFirstResponder(false), "the terminal had the keyboard before the tap")

        guard let point = terminalPoint(),
              let composer = AXDriver.waitForSettled(field, timeout: 3)?.accessibilityFrame else {
            return XCTFail("no terminal screen or composer")
        }
        XCTAssertLessThan(point.y, composer.minY - 200, "terminal point \(point) field \(composer)")
        TouchDriver.tap(at: point)

        XCTAssertTrue(Sched2.waitForTerminalFirstResponder(true), "the tap above the drawer did not reach the terminal")
        XCTAssertTrue(
            AXDriver.waitForAbsence("agent.drawer", timeout: 3), "the terminal's keyboard didn't dock the drawer"
        )
        XCTAssertNotNil(Sched2.button("agent.dock"))
        guard let terminal = AXDriver.waitForSettled("terminal.screen", timeout: 3) else {
            return XCTFail("no terminal screen")
        }
        XCTAssertTrue(AXDriver.isHittable(terminal))
        XCTAssertGreaterThan(terminal.accessibilityFrame.height, 100, "terminal \(terminal.accessibilityFrame)")

        // Back up, the drawer takes the keyboard from the terminal, and its composer keeps it.
        XCTAssertTrue(TouchDriver.tap("agent.dock"))
        XCTAssertNotNil(AXDriver.waitFor("agent.drawer", timeout: 3))
        XCTAssertTrue(Sched2.waitForTerminalFirstResponder(false), "the terminal kept the keyboard under the drawer")
        XCTAssertTrue(TouchDriver.tap(field))
        XCTAssertTrue(Sched2.waitForKeyboardFocus(field, true), "the composer did not take the keyboard")
        AppHarness.spin(timeout: 1)
        XCTAssertTrue(Sched2.hasKeyboardFocus(field), "the terminal took the keyboard back")
        XCTAssertTrue(Sched2.waitForTerminalFirstResponder(false))
        XCTAssertNotNil(AXDriver.find("agent.drawer"))
    }
}
