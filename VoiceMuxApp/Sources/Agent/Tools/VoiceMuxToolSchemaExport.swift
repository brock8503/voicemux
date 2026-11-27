import Foundation

/// Exports the tool catalog as ElevenLabs client-tool definitions, consumed by
/// `scripts/sync_agent_tools.py` through the snapshot fixture.
enum VoiceMuxToolSchemaExport {
    /// Seconds the agent waits for a tool result. Long enough for a user approval tap.
    static let approvalTimeoutSecs = 120
    static let defaultTimeoutSecs = 20

    static func elevenLabsClientTools(fullControl: Bool) throws -> Data {
        let entries: [[String: Any]] = try VoiceMuxToolCatalog.all(fullControl: fullControl).map { tool in
            let schemaData = try JSONEncoder().encode(tool.parameters)
            let schema = try JSONSerialization.jsonObject(with: schemaData)
            return [
                "type": "client",
                "name": tool.name,
                "description": tool.description,
                "parameters": prune(schema),
                "expects_response": true,
                "response_timeout_secs": timeout(for: tool),
            ]
        }
        return try JSONSerialization.data(
            withJSONObject: entries,
            options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        )
    }

    private static func timeout(for tool: VoiceMuxToolDefinition) -> Int {
        switch tool.tier {
        case .act, .destructive: return approvalTimeoutSecs
        case .read, .navigate:
            return tool.name == "run_command" || tool.name == "open_session" ? approvalTimeoutSecs : defaultTimeoutSecs
        }
    }

    /// Drops empty `required` arrays, which ElevenLabs rejects.
    private static func prune(_ value: Any) -> Any {
        if let object = value as? [String: Any] {
            var result: [String: Any] = [:]
            for (key, child) in object {
                if key == "required", let list = child as? [Any], list.isEmpty { continue }
                result[key] = prune(child)
            }
            return result
        }
        if let list = value as? [Any] { return list.map(prune) }
        return value
    }
}
