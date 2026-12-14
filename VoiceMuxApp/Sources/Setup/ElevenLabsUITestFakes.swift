#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

/// The ElevenLabs key and agent stand-ins for UI tests, so none touches the keychain or ElevenLabs:
/// - `VOICEMUX_UI_TEST_ELEVENLABS_KEY=saved`: a key already kept (otherwise none);
/// - `VOICEMUX_UI_TEST_ELEVENLABS_AGENT=ok|refuses|conflict|slow`: an agent that saves; one whose saves are refused
///   (HTTP 403); one changed elsewhere once, read more than two seconds after it was first read; one whose saves take
///   four seconds.
/// Under UI tests the key is always kept in memory, for that launch only.
enum ElevenLabsUITestFakes {
    static let savedKey = "sk_ui_test_key"

    static func access(environment: [String: String]) -> ElevenLabsAccess? {
        guard environment["VOICEMUX_UI_TESTING"] == "1" else { return nil }
        let key = environment["VOICEMUX_UI_TEST_ELEVENLABS_KEY"] == "saved" ? savedKey : nil
        return ElevenLabsAccess(
            keyStore: InMemoryElevenLabsKeyStore(apiKey: key),
            http: FakeElevenLabsAgentAPI(mode: environment["VOICEMUX_UI_TEST_ELEVENLABS_AGENT"] ?? "ok")
        )
    }
}

/// An agent named "VoiceMux" with a prompt, a first message and two tools. A PATCH merges and publishes a new
/// version, as ElevenLabs does.
private final class FakeElevenLabsAgentAPI: ElevenLabsToolSync.HTTP, @unchecked Sendable {
    private let mode: String
    private let lock = NSLock()
    private var prompt = """
        You are the voice of VoiceMux, a terminal on the user's iPhone that drives tmux on their Mac.

        Before running anything that changes files, say what you will run.
        """
    private var firstMessage = "Ready. Which session?"
    private var version = 1
    /// An hour before launch, so the page says the agent changed an hour ago.
    private let started = Date().timeIntervalSince1970.rounded() - 3_600
    private var changedElsewhere = false

    init(mode: String) {
        self.mode = mode
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let isPatch = request.httpMethod == "PATCH"
        try await Task.sleep(for: .milliseconds(isPatch && mode == "slow" ? 4_000 : 100))
        let url = request.url!
        let step = URLProtocol.property(forKey: ElevenLabsAPI.stepProperty, in: request) as? String
        let (status, body) = lock.withLock { handle(isPatch: isPatch, step: step, body: request.httpBody) }
        return (body.jsonData, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    private func handle(isPatch: Bool, step: String?, body: Data?) -> (Int, JSONValue) {
        if isPatch {
            if mode == "refuses" { return (403, .object([:])) }
            apply(body.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) })
            return (200, agent)
        }
        // Changed elsewhere just before the first save checks the agent: by the save's own read, not a clock, so a
        // quick edit can't save before the change arrives.
        if mode == "conflict", !changedElsewhere, step == ElevenLabsToolSync.Step.checkAgent.rawValue {
            changedElsewhere = true
            prompt += "\n\nChanged in the ElevenLabs dashboard."
            version += 1
        }
        return (200, agent)
    }

    private func apply(_ body: JSONValue?) {
        guard case .object(let top)? = body, case .object(let config)? = top["conversation_config"],
              case .object(let edit)? = config["agent"] else { return }
        if case .object(let fields)? = edit["prompt"], case .string(let text)? = fields["prompt"] { prompt = text }
        if case .string(let text)? = edit["first_message"] { firstMessage = text }
        version += 1
    }

    private var agent: JSONValue {
        .object([
            "name": .string("VoiceMux"),
            "version_id": .string("v\(version)"),
            "metadata": .object(["updated_at_unix_secs": .number(started + Double(version))]),
            "conversation_config": .object(["agent": .object([
                "first_message": .string(firstMessage),
                "prompt": .object([
                    "prompt": .string(prompt), "tool_ids": .array([.string("tool_a"), .string("tool_b")])
                ])
            ])])
        ])
    }
}
#endif
