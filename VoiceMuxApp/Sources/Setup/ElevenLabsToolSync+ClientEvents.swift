import Foundation

/// The agent's client events: what the conversation sends the app. ElevenLabs sends the user's words while they are
/// still being spoken (`tentative_user_transcript`) only when the agent lists it, and it isn't on by default, so the
/// app showed a spoken line only once it was complete. The sync adds it, keeping the rest of the list.
extension ElevenLabsToolSync {
    static let liveTranscriptEvent = "tentative_user_transcript"

    /// `agent`'s `conversation_config.conversation.client_events` with the live transcript event added, nil when it
    /// is there already, or when the agent has no list to add it to: a list made up here could drop events the
    /// server sends by default.
    static func clientEventsAddingLiveTranscripts(_ agent: [String: JSONValue]) -> [JSONValue]? {
        guard case .object(let config)? = agent["conversation_config"],
              case .object(let conversation)? = config["conversation"],
              case .array(let events)? = conversation["client_events"]
        else { return nil }
        guard !events.contains(.string(liveTranscriptEvent)) else { return nil }
        return events + [.string(liveTranscriptEvent)]
    }

    /// Writes `events` as the agent's client events. The PATCH merges objects, so the rest of the agent stays.
    func setClientEvents(_ events: [JSONValue], agentID: String, apiKey: String) async throws {
        let body = JSONValue.object([
            "conversation_config": .object(["conversation": .object(["client_events": .array(events)])])
        ])
        _ = try await ElevenLabsAPI(http: http).send(
            .enableLiveTranscripts, "PATCH", "/v1/convai/agents/\(agentID)", apiKey, body: body
        )
    }
}
