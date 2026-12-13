import Foundation

/// A replayable conversation script for `ScriptedAgentTransport`.
///
/// JSON shape:
/// `{"steps":[{"on":"text","match":"hello","emit":[{"type":"agent","text":"echo: {text}","final":true}]}]}`
/// `{text}` in agent, user and speech text is replaced by the text that triggered the step.
/// `"paceReplies":true` shows a voice conversation's replies as they are spoken (`AgentReplyReveal`), with the
/// script's `speech` emissions as their audio alignment.
struct AgentScript: Codable, Equatable, Sendable {
    var steps: [Step]
    var paceReplies: Bool?

    enum Trigger: String, Codable, Sendable { case start, text, context }

    struct Step: Codable, Equatable, Sendable {
        var on: Trigger
        var match: String?
        var emit: [Emission]

        init(on: Trigger, match: String? = nil, emit: [Emission]) {
            self.on = on
            self.match = match
            self.emit = emit
        }
    }

    enum Emission: Equatable, Sendable {
        case phase(AgentPhase)
        case activity(AgentActivity)
        case agent(text: String, final: Bool)
        /// What the user said; a non-final one is a tentative transcript, which the next user line replaces.
        case user(text: String, final: Bool = true)
        case toolCall(id: String, name: String, arguments: JSONValue)
        case audioLevel(Float)
        /// An MCP call the host server holds for approval, as the ElevenLabs transport reports one.
        case mcpApproval(id: String, name: String, arguments: JSONValue)
        /// Waits before the next emission, as a late reply would.
        case delay(milliseconds: Int)
        /// Posts the start of an audio interruption (an incoming call), as iOS does, for UI tests.
        case interruption
        /// The agent's voice speaking `text` from now, one character every `msPerCharacter`: the newest reply's
        /// audio alignment, in a script that paces replies.
        case speech(text: String, msPerCharacter: Int)
        /// The user cuts in while the agent speaks: the reply being shown stops where its voice did.
        case cutIn
    }

    enum LoadError: Error, Equatable { case notFound(String) }

    static func load(named name: String, bundle: Bundle = .main) throws -> AgentScript {
        guard let url = bundle.url(forResource: name, withExtension: "json", subdirectory: "AgentScripts") else { throw LoadError.notFound(name) }
        return try JSONDecoder().decode(AgentScript.self, from: Data(contentsOf: url))
    }
}

enum JSONValue: Codable, Equatable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    var foundationObject: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let v): return v
        case .number(let v): return v == v.rounded() && abs(v) < 1e15 ? Int(v) as Any : v
        case .string(let v): return v
        case .array(let v): return v.map(\.foundationObject)
        case .object(let v): return v.mapValues(\.foundationObject)
        }
    }

    var jsonData: Data {
        (try? JSONSerialization.data(withJSONObject: foundationObject, options: [.sortedKeys, .fragmentsAllowed])) ?? Data("{}".utf8)
    }
}

extension AgentScript.Emission: Codable {
    private enum Key: String, CodingKey {
        case type, phase, message, activity, text, final, id, name, arguments, level, ms
        case tokenStatus
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "phase":
            self = .phase(try Self.phase(in: c))
        case "activity":
            self = .activity(try Self.activity(in: c))
        case "agent":
            self = .agent(text: try c.decode(String.self, forKey: .text), final: try c.decodeIfPresent(Bool.self, forKey: .final) ?? true)
        case "user":
            self = .user(
                text: try c.decode(String.self, forKey: .text),
                final: try c.decodeIfPresent(Bool.self, forKey: .final) ?? true)
        case "toolCall":
            self = .toolCall(
                id: try c.decode(String.self, forKey: .id),
                name: try c.decode(String.self, forKey: .name),
                arguments: try c.decodeIfPresent(JSONValue.self, forKey: .arguments) ?? .object([:]))
        case "audioLevel":
            self = .audioLevel(try c.decode(Float.self, forKey: .level))
        case "mcpApproval":
            self = .mcpApproval(
                id: try c.decode(String.self, forKey: .id),
                name: try c.decode(String.self, forKey: .name),
                arguments: try c.decodeIfPresent(JSONValue.self, forKey: .arguments) ?? .object([:]))
        case "delay":
            self = .delay(milliseconds: try c.decode(Int.self, forKey: .ms))
        default:
            self = try Self.liveEmission(type, in: c)
        }
    }

    /// The emissions of an interrupted or paced conversation.
    private static func liveEmission(_ type: String, in container: KeyedDecodingContainer<Key>) throws -> Self {
        switch type {
        case "interruption":
            return .interruption
        case "speech":
            return .speech(
                text: try container.decode(String.self, forKey: .text),
                msPerCharacter: try container.decode(Int.self, forKey: .ms))
        case "cutIn":
            return .cutIn
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type, in: container, debugDescription: "Unknown emission \(type)")
        }
    }

    private static func phase(in container: KeyedDecodingContainer<Key>) throws -> AgentPhase {
        let name = try container.decode(String.self, forKey: .phase)
        var message = try container.decodeIfPresent(String.self, forKey: .message)
        // A token endpoint answering this status: the words a real launch shows for it.
        if let status = try container.decodeIfPresent(Int.self, forKey: .tokenStatus) {
            message = AgentConfigurationError.tokenRequestFailed(AgentTokenFailure(status: status)).localizedDescription
        }
        switch name {
        case "idle": return .idle
        case "connecting": return .connecting
        case "live": return .live
        case "ended": return .ended(reason: message)
        case "failed": return .failed(message: message ?? "Failed")
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .phase, in: container, debugDescription: "Unknown phase \(name)"
            )
        }
    }

    private static func activity(in container: KeyedDecodingContainer<Key>) throws -> AgentActivity {
        let name = try container.decode(String.self, forKey: .activity)
        switch name {
        case "listening": return .listening
        case "thinking": return .thinking
        case "speaking": return .speaking
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .activity, in: container, debugDescription: "Unknown activity \(name)"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        switch self {
        case .phase(let phase):
            try c.encode("phase", forKey: .type)
            switch phase {
            case .idle: try c.encode("idle", forKey: .phase)
            case .connecting: try c.encode("connecting", forKey: .phase)
            case .live: try c.encode("live", forKey: .phase)
            case .ended(let reason):
                try c.encode("ended", forKey: .phase)
                try c.encodeIfPresent(reason, forKey: .message)
            case .failed(let message):
                try c.encode("failed", forKey: .phase)
                try c.encode(message, forKey: .message)
            }
        case .activity(let activity):
            try c.encode("activity", forKey: .type)
            try c.encode("\(activity)", forKey: .activity)
        case .agent(let text, let final):
            try c.encode("agent", forKey: .type)
            try c.encode(text, forKey: .text)
            try c.encode(final, forKey: .final)
        case .user(let text, let final):
            try c.encode("user", forKey: .type)
            try c.encode(text, forKey: .text)
            try c.encode(final, forKey: .final)
        case .toolCall(let id, let name, let arguments):
            try c.encode("toolCall", forKey: .type)
            try c.encode(id, forKey: .id)
            try c.encode(name, forKey: .name)
            try c.encode(arguments, forKey: .arguments)
        case .audioLevel(let level):
            try c.encode("audioLevel", forKey: .type)
            try c.encode(level, forKey: .level)
        case .mcpApproval(let id, let name, let arguments):
            try c.encode("mcpApproval", forKey: .type)
            try c.encode(id, forKey: .id)
            try c.encode(name, forKey: .name)
            try c.encode(arguments, forKey: .arguments)
        case .delay(let milliseconds):
            try c.encode("delay", forKey: .type)
            try c.encode(milliseconds, forKey: .ms)
        default:
            try encodeLiveEmission(into: &c)
        }
    }

    private func encodeLiveEmission(into container: inout KeyedEncodingContainer<Key>) throws {
        switch self {
        case .speech(let text, let msPerCharacter):
            try container.encode("speech", forKey: .type)
            try container.encode(text, forKey: .text)
            try container.encode(msPerCharacter, forKey: .ms)
        case .cutIn:
            try container.encode("cutIn", forKey: .type)
        default:
            try container.encode("interruption", forKey: .type)
        }
    }
}
