import Foundation

struct VoiceMuxToolDefinition: Sendable {
    let name: String
    let description: String
    let tier: AgentToolTier
    let parameters: JSONSchema
    /// The tool acts on the open terminal, so it fails on Home before asking for approval.
    let needsTerminal: Bool
    let handler: @MainActor @Sendable (AgentToolArguments, any VoiceMuxAppControlling) async throws -> AgentToolOutput
}

struct AgentToolOutput: Encodable, Equatable, Sendable {
    let object: [String: JSONValue]

    init(_ object: [String: JSONValue]) { self.object = object }

    func encode(to encoder: Encoder) throws {
        try object.encode(to: encoder)
    }

    /// The output as a JSON object string with sorted keys, as sent to the agent.
    /// Throws when a value can't be encoded (a non-finite number).
    func jsonString() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }

    /// Every string value, at any depth, passed through `transform`. Keys are kept.
    func mapStrings(_ transform: (String) -> String) -> AgentToolOutput {
        AgentToolOutput(object.mapValues { $0.mapStrings(transform) })
    }
}

extension JSONValue {
    /// `value` encoded to JSON and read back, so tool outputs can embed model types.
    init(encoding value: some Encodable) throws {
        let data = try JSONEncoder().encode(value)
        self = try JSONDecoder().decode(JSONValue.self, from: data)
    }

    func mapStrings(_ transform: (String) -> String) -> JSONValue {
        switch self {
        case .string(let text): return .string(transform(text))
        case .array(let items): return .array(items.map { $0.mapStrings(transform) })
        case .object(let fields): return .object(fields.mapValues { $0.mapStrings(transform) })
        case .null, .bool, .number: return self
        }
    }
}

enum AgentToolArgumentError: LocalizedError, Equatable {
    case missing(String)
    case wrongType(String, expected: String)
    case outOfRange(String, ClosedRange<Int>)
    /// A value of the right type that is still unusable; `message` names the field.
    case invalid(String, message: String)

    var errorDescription: String? {
        switch self {
        case .missing(let key): return "\(key) is required."
        case .outOfRange(let key, let range): return "\(key) must be between \(range.lowerBound) and \(range.upperBound)."
        case .invalid(_, let message): return message
        case .wrongType(let key, let expected): let article = "aeiou".contains(expected.first ?? "x") ? "an" : "a"
            return "\(key) must be \(article) \(expected)."
        }
    }
}

struct AgentToolArguments: Sendable {
    private let values: [String: JSONValue]
    /// The time the router has left for this call, set by the router and never by the agent's JSON.
    /// Nil outside the router.
    private(set) var budget: Duration?

    init(_ data: Data) throws {
        if data.isEmpty {
            values = [:]
            return
        }
        guard let object = try? JSONDecoder().decode([String: JSONValue].self, from: data) else {
            throw AgentToolArgumentError.wrongType("arguments", expected: "JSON object")
        }
        values = object
    }

    private init(values: [String: JSONValue], budget: Duration?) {
        self.values = values
        self.budget = budget
    }

    /// A copy with `key` set to `value`.
    func setting(_ key: String, to value: JSONValue) -> AgentToolArguments {
        var copy = values
        copy[key] = value
        return AgentToolArguments(values: copy, budget: budget)
    }

    /// A copy whose `pane` is written as the screen lists it: the agent may send `3` or ` %3` for `%3`, which app
    /// control accepts, but approvals pin and check the pane by that id. Anything else is left as sent.
    func withCanonicalPane() -> AgentToolArguments {
        guard case .string(let raw)? = values["pane"] else { return self }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let digits = trimmed.hasPrefix("%") ? trimmed.dropFirst() : Substring(trimmed)
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return self }
        let canonical = "%" + digits
        return canonical == raw ? self : setting("pane", to: .string(canonical))
    }

    /// A copy whose `budget` is `budget`.
    func withBudget(_ budget: Duration) -> AgentToolArguments {
        AgentToolArguments(values: values, budget: budget)
    }

    private func present(_ key: String) -> JSONValue? {
        guard let value = values[key], value != .null else { return nil }
        return value
    }

    func string(_ key: String) throws -> String {
        guard let raw = present(key) else { throw AgentToolArgumentError.missing(key) }
        guard case .string(let value) = raw else { throw AgentToolArgumentError.wrongType(key, expected: "string") }
        return value
    }

    func optionalString(_ key: String) -> String? {
        if case .string(let value)? = values[key] { return value }
        return nil
    }

    func int(_ key: String, default fallback: Int?) throws -> Int {
        guard let raw = present(key) else {
            if let fallback { return fallback }
            throw AgentToolArgumentError.missing(key)
        }
        guard case .number(let number) = raw, number == number.rounded(), abs(number) < 1e15 else {
            throw AgentToolArgumentError.wrongType(key, expected: "integer")
        }
        return Int(number)
    }

    func int(_ key: String, default fallback: Int?, in range: ClosedRange<Int>) throws -> Int {
        let value = try int(key, default: fallback)
        guard range.contains(value) else { throw AgentToolArgumentError.outOfRange(key, range) }
        return value
    }

    /// The string at `key`, or nil when absent or null; throws when it is another type.
    func stringIfPresent(_ key: String) throws -> String? {
        guard present(key) != nil else { return nil }
        return try string(key)
    }

    /// The integer at `key`, or nil when absent or null; throws when it is another type.
    func intIfPresent(_ key: String) throws -> Int? {
        guard present(key) != nil else { return nil }
        return try int(key, default: nil)
    }

    /// A required boolean.
    func bool(_ key: String) throws -> Bool {
        guard present(key) != nil else { throw AgentToolArgumentError.missing(key) }
        return try bool(key, default: false)
    }

    func bool(_ key: String, default fallback: Bool) throws -> Bool {
        guard let raw = present(key) else { return fallback }
        guard case .bool(let value) = raw else { throw AgentToolArgumentError.wrongType(key, expected: "boolean") }
        return value
    }

    func strings(_ key: String) throws -> [String] {
        guard let raw = present(key) else { throw AgentToolArgumentError.missing(key) }
        guard case .array(let items) = raw else { throw AgentToolArgumentError.wrongType(key, expected: "array of strings") }
        return try items.map {
            guard case .string(let value) = $0 else { throw AgentToolArgumentError.wrongType(key, expected: "array of strings") }
            return value
        }
    }
}
