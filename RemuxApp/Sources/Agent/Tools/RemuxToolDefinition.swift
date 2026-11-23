import Foundation

struct RemuxToolDefinition: Sendable {
    let name: String
    let description: String
    let tier: AgentToolTier
    let parameters: JSONSchema
    let tmuxOnly: Bool
    let handler: @MainActor @Sendable (AgentToolArguments, any RemuxAppControlling) async throws -> AgentToolOutput
}

struct AgentToolOutput: Encodable, Equatable, Sendable {
    let object: [String: JSONValue]

    init(_ object: [String: JSONValue]) { self.object = object }

    func encode(to encoder: Encoder) throws {
        try object.encode(to: encoder)
    }
}

enum AgentToolArgumentError: LocalizedError, Equatable {
    case missing(String)
    case wrongType(String, expected: String)

    var errorDescription: String? {
        switch self {
        case .missing(let key): return "\(key) is required."
        case .wrongType(let key, let expected): let article = "aeiou".contains(expected.first ?? "x") ? "an" : "a"
            return "\(key) must be \(article) \(expected)."
        }
    }
}

struct AgentToolArguments: Sendable {
    private let values: [String: JSONValue]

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
