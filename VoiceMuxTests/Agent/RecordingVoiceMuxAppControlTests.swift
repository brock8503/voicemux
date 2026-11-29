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

}
#endif
