import Foundation

extension AgentSession {
    /// The host-server calls whose records are still running.
    var runningHostCallIDs: [String] {
        transcript.compactMap { item in
            guard case .tool(let record) = item, record.status == .running else { return nil }
            return mcpRecordIDs.contains(record.id) ? record.id : nil
        }
    }

    /// Fails, with `fail`, each host-server call still running, for a conversation that is over or carried on by a
    /// new one. Only the server finishes such a record, so it would otherwise stay running for good.
    func failRunningHostCalls(_ fail: (String) -> Void) {
        let ids = runningHostCallIDs
        guard !ids.isEmpty else { return }
        VoiceMuxLog.info(.agent, "hostCalls.failedAtEnd", ["count": ids.count])
        ids.forEach(fail)
    }

    /// A line of the conversation a voice one carries on, `Speaker: text`; nil for one with no words.
    static func contextLine(_ speaker: String, _ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : "\(speaker): \(text)"
    }
}
