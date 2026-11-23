import Foundation

/// The subset of JSON Schema used to describe tool parameters.
indirect enum JSONSchema: Encodable, Equatable, Sendable {
    case object(properties: [String: JSONSchema], required: [String], description: String? = nil)
    case string(description: String, enumValues: [String]? = nil)
    case integer(description: String, minimum: Int? = nil, maximum: Int? = nil)
    case boolean(description: String)
    case array(items: JSONSchema, description: String)

    private enum CodingKeys: String, CodingKey {
        case type, properties, required, description, items, minimum, maximum
        case enumValues = "enum"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .object(let properties, let required, let description):
            try c.encode("object", forKey: .type)
            try c.encode(properties, forKey: .properties)
            try c.encode(required, forKey: .required)
            try c.encodeIfPresent(description, forKey: .description)
        case .string(let description, let enumValues):
            try c.encode("string", forKey: .type)
            try c.encode(description, forKey: .description)
            try c.encodeIfPresent(enumValues, forKey: .enumValues)
        case .integer(let description, let minimum, let maximum):
            try c.encode("integer", forKey: .type)
            try c.encode(description, forKey: .description)
            try c.encodeIfPresent(minimum, forKey: .minimum)
            try c.encodeIfPresent(maximum, forKey: .maximum)
        case .boolean(let description):
            try c.encode("boolean", forKey: .type)
            try c.encode(description, forKey: .description)
        case .array(let items, let description):
            try c.encode("array", forKey: .type)
            try c.encode(items, forKey: .items)
            try c.encode(description, forKey: .description)
        }
    }
}
