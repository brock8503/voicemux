import Foundation

/// History as text: a token estimate, and turns serialized as a record (modelled on pi's), which the model reads as
/// what happened rather than a conversation to continue.
enum AgentHistoryText {
    /// Characters / 4, rounded up.
    static func tokens(_ text: String) -> Int { (text.count + 3) / 4 }

    static func serialize(_ turns: [AgentHistoryTurn], turnCharacters: Int = 2000) -> String {
        turns.map { turn in
            switch turn.kind {
            case .user: "[User]: \(clipped(turn.text, to: turnCharacters))"
            case .agent: "[Agent]: \(clipped(turn.text, to: turnCharacters))"
            case .tool:
                "[Agent tool calls]: \(turn.text)(\(turn.targets.joined(separator: ", ")))"
                    + (turn.outcome.map { " → \($0)" } ?? "")
            }
        }.joined(separator: "\n")
    }

    private static func clipped(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + " [\(text.count - limit) more characters]"
    }
}
