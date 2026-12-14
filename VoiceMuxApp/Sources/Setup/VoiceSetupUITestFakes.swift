#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Combine
import Foundation

/// The Voice step's stand-ins for UI tests, so none touches the real pasteboard, ElevenLabs or the microphone:
/// - `VOICEMUX_UI_TEST_SETUP_VOICE_CLIPBOARD=<text>`: a pasteboard holding `<text>`, changed while the app was away;
/// - `VOICEMUX_UI_TEST_SETUP_VOICE_SYNC=ok|failed`: an ElevenLabs with an agent that has no tools yet, or one that
///   refuses the key;
/// - `VOICEMUX_UI_TEST_SETUP_VOICE_CALL=ok|failed`: a call that goes live and hears the agent, or fails.
@MainActor enum VoiceSetupUITestFakes {
    static func apply(to dependencies: inout VoiceSetupStep.Dependencies, environment: [String: String]) {
        guard environment["VOICEMUX_UI_TESTING"] == "1" else { return }
        if let text = environment["VOICEMUX_UI_TEST_SETUP_VOICE_CLIPBOARD"] {
            let pasteboard = ChangingPasteboard(text: text)
            dependencies.pasteboard = { pasteboard }
        }
        if let mode = environment["VOICEMUX_UI_TEST_SETUP_VOICE_SYNC"] {
            let http = FakeElevenLabsAPI(refusesKey: mode == "failed")
            dependencies.makeSync = { fullControl in try ElevenLabsToolSync(http: http, fullControl: fullControl) }
        }
        if let mode = environment["VOICEMUX_UI_TEST_SETUP_VOICE_CALL"] {
            dependencies.makeCall = { scriptedCall(answers: mode == "ok") }
        }
    }

    private static func scriptedCall(answers: Bool) -> VoiceSetupCall {
        let updates = CurrentValueSubject<VoiceSetupCall.Update, Never>(.init(phase: .idle, agentLines: 0))
        return VoiceSetupCall(
            updates: updates.eraseToAnyPublisher(),
            launch: {
                updates.send(.init(phase: .connecting, agentLines: 0))
                try? await Task.sleep(for: .milliseconds(300))
                guard answers else {
                    updates.send(.init(phase: .failed(message: "The agent couldn't be reached."), agentLines: 0))
                    return
                }
                updates.send(.init(phase: .live, agentLines: 0))
                try? await Task.sleep(for: .milliseconds(300))
                updates.send(.init(phase: .live, agentLines: 1))
            },
            end: {
                updates.send(.init(phase: .ended(reason: nil), agentLines: updates.value.agentLines))
            }
        )
    }
}

/// Holds one text, and counts a change on every look at its change count: each return finds something new.
@MainActor private final class ChangingPasteboard: VoiceSetupPasteboard {
    private let text: String
    private var count = 0

    init(text: String) {
        self.text = text
    }

    var changeCount: Int {
        count += 1
        return count
    }

    var hasStrings: Bool { !text.isEmpty }
    var string: String? { text }
}

/// An agent named "VoiceMux" with no tools in an empty workspace, or a server that refuses every key.
private final class FakeElevenLabsAPI: ElevenLabsToolSync.HTTP, @unchecked Sendable {
    private let refusesKey: Bool
    private let lock = NSLock()
    private var created = 0

    /// ElevenLabs' default client events, without the live user transcripts.
    private static let conversation = JSONValue.object([
        "client_events": .array(["audio", "interruption", "user_transcript", "agent_response"].map(JSONValue.string))
    ])

    init(refusesKey: Bool) {
        self.refusesKey = refusesKey
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await Task.sleep(for: .milliseconds(50))
        let url = request.url!
        func answer(_ value: JSONValue, status: Int = 200) -> (Data, HTTPURLResponse) {
            (value.jsonData, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        if refusesKey { return answer(.object([:]), status: 401) }
        switch (request.httpMethod ?? "GET", url.path) {
        case ("GET", "/v1/convai/tools"):
            return answer(.object(["tools": .array([]), "has_more": .bool(false)]))
        case ("GET", _):
            return answer(.object([
                "name": .string("VoiceMux"),
                "conversation_config": .object(["conversation": Self.conversation, "agent": .object(["prompt": .object([
                    "tool_ids": .array([]), "tools": .array([]),
                ])])]),
            ]))
        case ("POST", _):
            let id = lock.withLock {
                created += 1
                return created
            }
            return answer(.object(["id": .string("tool_\(id)")]))
        default:
            return answer(.object([:]))
        }
    }
}
#endif
