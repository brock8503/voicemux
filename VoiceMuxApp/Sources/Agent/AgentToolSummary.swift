import Foundation

enum AgentToolSummary {
    /// Formats tool arguments as `key: value` pairs in alphabetical key order.
    /// Strings are quoted, arrays render as `[a, b]`. Invalid JSON falls back to raw text.
    static func format(name: String, arguments: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: arguments) as? [String: Any] else {
            return String(decoding: arguments, as: UTF8.self)
        }
        return object.keys.sorted().map { "\($0): \(render(object[$0] as Any, quoted: true))" }.joined(separator: ", ")
    }

    private static func render(_ value: Any, quoted: Bool) -> String {
        switch value {
        case let string as String:
            return quoted ? "\"\(string)\"" : string
        case let array as [Any]:
            return "[" + array.map { render($0, quoted: false) }.joined(separator: ", ") + "]"
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
            return number.stringValue
        case is NSNull:
            return "null"
        default:
            if JSONSerialization.isValidJSONObject(value),
               let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) {
                return String(decoding: data, as: UTF8.self)
            }
            return "\(value)"
        }
    }
}
