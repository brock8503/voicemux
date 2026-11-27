#if DEBUG
import XCTest
@testable import VoiceMux

@MainActor
final class RecordingVoiceMuxAppControlTests: XCTestCase {
    /// The environment a UI test that replays an agent script launches with, which turns the probe on.
    private static let probeOn = ["VOICEMUX_UI_TEST_AGENT_SCRIPT": "live-on-start"]

    func testRecordsNothingWhenTheProbeIsOff() async throws {
        let fake = FakeVoiceMuxAppControl()
        fake.paneText = AgentPaneText(pane: "%2", text: "hello", truncated: false)
        let recorder = RecordingVoiceMuxAppControl(wrapping: fake, environment: [:])

        let text = try await recorder.readPane("%2", lines: 5)
        try await recorder.typeText("secret", submit: true, pane: nil)

        XCTAssertFalse(recorder.isRecording)
        XCTAssertEqual(text.text, "hello")
        XCTAssertEqual(recorder.calls, [], "nothing is recorded while the probe is off")
        XCTAssertEqual(fake.calls.count, 2, "calls still forward")
    }

    func testRecordsThenForwards() async throws {
        let fake = FakeVoiceMuxAppControl()
        fake.paneText = AgentPaneText(pane: "%2", text: "hello", truncated: false)
        let recorder = RecordingVoiceMuxAppControl(wrapping: fake, environment: Self.probeOn)

        let text = try await recorder.readPane("%2", lines: 5)
        try await recorder.typeText("ls\n", submit: true, pane: nil)

        XCTAssertEqual(text.text, "hello")
        XCTAssertEqual(recorder.calls, ["readPane(%2, lines: 5)", #"typeText(ls\n, submit: true, pane: nil)"#])
        XCTAssertEqual(fake.calls, recorder.calls)
    }

    func testCannedReplyAnswersWithoutForwarding() async throws {
        let fake = FakeVoiceMuxAppControl()
        let recorder = RecordingVoiceMuxAppControl(wrapping: fake, environment: Self.probeOn.merging([
            "VOICEMUX_UI_TEST_AGENT_CONTROL_REPLIES": #"{"readPane":{"pane":"%0","text":"DrainTests failed","truncated":true}}"#,
        ]) { $1 })

        let text = try await recorder.readPane(nil, lines: 40)

        XCTAssertEqual(text, AgentPaneText(pane: "%0", text: "DrainTests failed", truncated: true))
        XCTAssertEqual(recorder.calls, ["readPane(nil, lines: 40)"])
        XCTAssertEqual(fake.calls, [], "a canned reply is not forwarded")
    }

    func testMethodsWithoutCannedRepliesStillForward() async throws {
        let fake = FakeVoiceMuxAppControl()
        fake.paneText = AgentPaneText(pane: "%2", text: "live", truncated: false)
        let recorder = RecordingVoiceMuxAppControl(wrapping: fake, environment: Self.probeOn.merging([
            "VOICEMUX_UI_TEST_AGENT_CONTROL_REPLIES": #"{"sessions":[]}"#,
        ]) { $1 })
        let text = try await recorder.readPane("%2", lines: 5)
        XCTAssertEqual(text.text, "live")
        XCTAssertEqual(fake.calls, ["readPane(%2, lines: 5)"])
    }

    func testRecordsThrowingCallBeforeForwarding() async {
        let fake = FakeVoiceMuxAppControl()
        fake.errors["openSession"] = AgentControlError.noTerminal
        let recorder = RecordingVoiceMuxAppControl(wrapping: fake, environment: Self.probeOn)
        do {
            try await recorder.openSession(server: "a", session: "b")
            XCTFail("expected throw")
        } catch {
            XCTAssertEqual(error as? AgentControlError, .noTerminal)
        }
        XCTAssertEqual(recorder.calls, ["openSession(a, b)"])
    }

    func testFormatMatchesFake() async throws {
        let fake = FakeVoiceMuxAppControl()
        let recorder = RecordingVoiceMuxAppControl(wrapping: fake, environment: Self.probeOn)
        let keys = [
            AgentKey(base: .up, control: true, meta: true, shift: true),
            AgentKey(base: .character("c"), control: true, meta: false, shift: false),
            AgentKey(base: .function(5), control: false, meta: false, shift: false),
        ]
        _ = recorder.servers()
        _ = try await recorder.sessions(onServer: "mac")
        try await recorder.openSession(server: "mac", session: "logs")
        try recorder.switchSession("logs")
        await recorder.goHome()
        try recorder.focusWindow("2")
        try recorder.focusPane("%3")
        try recorder.setPaneZoomed(true)
        try recorder.openHerdrWorkspace("w")
        _ = try await recorder.readPane(nil, lines: 40)
        try await recorder.typeText("a\r\nb", submit: false, pane: "%1")
        try recorder.sendKeys(keys, pane: nil)
        _ = try await recorder.runCommand("ls", pane: "%1", budget: .seconds(115))
        try recorder.newWindow(name: nil)
        try recorder.splitPane(.right, pane: nil)
        try recorder.renameWindow("1", to: "x")
        try await recorder.runShortcut(named: "deploy", pane: nil)
        _ = recorder.settings()
        await recorder.updateSettings(theme: nil, fontSize: 14)
        try recorder.closePane("%1")
        try recorder.closeWindow("1")
        try await recorder.killSession("s")
        try await recorder.disconnect(nil)
        _ = try await recorder.tmux("list-panes")
        _ = recorder.agents()

        XCTAssertEqual(recorder.calls.count, 25)
        XCTAssertEqual(recorder.calls, fake.calls)
    }
}
#endif
