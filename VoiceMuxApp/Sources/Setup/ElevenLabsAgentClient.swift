import Foundation

/// What Settings edits of an ElevenLabs agent, as it was read: the system prompt
/// (`conversation_config.agent.prompt.prompt`) and the first message (`conversation_config.agent.first_message`),
/// with what tells one reading of the agent from a later one.
struct ElevenLabsAgentSettings: Equatable, Sendable {
    var name: String?
    var prompt: String
    var firstMessage: String
    /// `metadata.updated_at_unix_secs`: when the agent last changed, anywhere.
    var updatedAt: Date?
    /// `version_id`: every change publishes a new version.
    var versionID: String?
    /// `conversation_config.agent.prompt.tool_ids`, so a save that loses them can put them back.
    var toolIDs: [String]

    /// Whether `other` is the same version of the agent: nothing changed it between the two readings.
    func isSameVersion(as other: ElevenLabsAgentSettings) -> Bool {
        updatedAt == other.updatedAt && versionID == other.versionID
    }
}

/// Reads an agent's prompt and first message, and saves them.
///
/// A save sends only the fields that changed, in the partial shape the tool sync already sends for `tool_ids`
/// (`PATCH /v1/convai/agents/{id}`), so the prompt's tools, its LLM and everything else are left to ElevenLabs.
/// ElevenLabs has no precondition for a PATCH, so a save first reads the agent again: changed since it was loaded,
/// it is a conflict and nothing is written, unless the user chose to overwrite. Should the answer show the prompt's
/// tools gone, the save puts back the ones it read just before, with the prompt's text.
struct ElevenLabsAgentClient: Sendable {
    typealias Failure = ElevenLabsToolSync.Failure

    enum SaveOutcome: Equatable, Sendable {
        /// Saved; `restoredTools` when the tool ids had to be put back.
        case saved(ElevenLabsAgentSettings, restoredTools: Bool)
        /// The agent changed since it was loaded; nothing was written. The agent as it is now.
        case conflict(ElevenLabsAgentSettings)
    }

    let http: any ElevenLabsToolSync.HTTP

    init(http: any ElevenLabsToolSync.HTTP = URLSessionHTTP()) {
        self.http = http
    }

    func load(agentID: String, apiKey: String) async throws -> ElevenLabsAgentSettings {
        try await read(.readAgent, agentID: agentID, apiKey: apiKey)
    }

    /// Saves `prompt` and `firstMessage` over `loaded`, the agent as the editor read it.
    func save(
        prompt: String,
        firstMessage: String,
        over loaded: ElevenLabsAgentSettings,
        agentID: String,
        apiKey: String,
        overwrite: Bool = false
    ) async throws -> SaveOutcome {
        let current = try await read(.checkAgent, agentID: agentID, apiKey: apiKey)
        if !overwrite, !current.isSameVersion(as: loaded) { return .conflict(current) }
        let fields = Self.changedFields(prompt: prompt, firstMessage: firstMessage, from: current)
        guard !fields.isEmpty else { return .saved(current, restoredTools: false) }
        let path = "/v1/convai/agents/\(agentID)"
        let api = ElevenLabsAPI(http: http)
        var saved = try await settings(
            after: api.send(.saveAgent, "PATCH", path, apiKey, body: Self.body(fields)),
            agentID: agentID, apiKey: apiKey
        )
        guard saved.toolIDs != current.toolIDs else { return .saved(saved, restoredTools: false) }
        // With the prompt's text, which a write that replaced the prompt object would have lost along with them.
        let tools = Self.body(prompt: [
            "prompt": .string(prompt), "tool_ids": .array(current.toolIDs.map(JSONValue.string))
        ])
        saved = try await settings(
            after: api.send(.restoreTools, "PATCH", path, apiKey, body: tools), agentID: agentID, apiKey: apiKey
        )
        return .saved(saved, restoredTools: true)
    }

    /// The agent after a write: as its answer describes it, or, when the answer doesn't, as read again. Either way
    /// it carries the new version, so the next save doesn't take the app's own write for someone else's.
    private func settings(after answer: Data, agentID: String, apiKey: String) async throws -> ElevenLabsAgentSettings {
        if let settings = Self.settings((try? ElevenLabsAPI.object(.saveAgent, answer)) ?? [:]) { return settings }
        return try await read(.checkAgent, agentID: agentID, apiKey: apiKey)
    }

    /// The fields of `current` that the edit changes, by their name under `conversation_config.agent`.
    static func changedFields(
        prompt: String, firstMessage: String, from current: ElevenLabsAgentSettings
    ) -> [String: String] {
        var fields: [String: String] = [:]
        if prompt != current.prompt { fields["prompt"] = prompt }
        if firstMessage != current.firstMessage { fields["first_message"] = firstMessage }
        return fields
    }

    /// The PATCH body for `fields`: the prompt under `prompt.prompt`, the first message under `first_message`.
    static func body(_ fields: [String: String]) -> JSONValue {
        var agent: [String: JSONValue] = [:]
        if let prompt = fields["prompt"] { agent["prompt"] = .object(["prompt": .string(prompt)]) }
        if let first = fields["first_message"] { agent["first_message"] = .string(first) }
        return .object(["conversation_config": .object(["agent": .object(agent)])])
    }

    static func body(prompt: [String: JSONValue]) -> JSONValue {
        .object(["conversation_config": .object(["agent": .object(["prompt": .object(prompt)])])])
    }

    /// The agent as an answer describes it; nil when the answer has no agent prompt (an empty PATCH answer).
    static func settings(_ agent: [String: JSONValue]) -> ElevenLabsAgentSettings? {
        guard let config = agent["conversation_config"]?.objectValue?["agent"]?.objectValue,
              let prompt = config["prompt"]?.objectValue else { return nil }
        let updated = agent["metadata"]?.objectValue?["updated_at_unix_secs"]?.numberValue
        return ElevenLabsAgentSettings(
            name: agent["name"]?.stringValue,
            prompt: prompt["prompt"]?.stringValue ?? "",
            firstMessage: config["first_message"]?.stringValue ?? "",
            updatedAt: updated.map { Date(timeIntervalSince1970: $0) },
            versionID: agent["version_id"]?.stringValue,
            toolIDs: prompt["tool_ids"]?.arrayValue?.compactMap(\.stringValue) ?? []
        )
    }

    private func read(
        _ step: ElevenLabsToolSync.Step, agentID: String, apiKey: String
    ) async throws -> ElevenLabsAgentSettings {
        guard ElevenLabsToolSync.isValidID(agentID) else { throw Failure.invalidAgentID }
        let data = try await ElevenLabsAPI(http: http).send(step, "GET", "/v1/convai/agents/\(agentID)", apiKey)
        guard let settings = Self.settings(try ElevenLabsAPI.object(step, data)) else {
            throw Failure.unreadable(step)
        }
        return settings
    }
}

private extension JSONValue {
    var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var numberValue: Double? {
        if case .number(let value) = self { return value }
        return nil
    }
}
