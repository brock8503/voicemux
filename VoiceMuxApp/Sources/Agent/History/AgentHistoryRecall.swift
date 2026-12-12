import Foundation

/// The `recall_history` client tool: a keyword search of the kept turns. `AgentSession` answers it from its
/// `AgentHistoryKeeper`; the catalog's handler answers only where no history is kept (tests, UI tests).
enum AgentHistoryRecall {
    static let name = "recall_history"
    static let description = """
        Searches what the user and you said and did in earlier conversations on this phone over the last 7 days \
        (secrets scrubbed) for keywords; returns the best matches, each with when, the server and session, who \
        spoke or which tool ran, and the words. Use when the user refers to something from before ("like \
        yesterday", "that deploy", "what did we change in the api") that the memory at the start of this \
        conversation doesn't cover.
        """
    static let defaultLimit = 5
    static let limits = 1...20
    /// The longest text a match returns.
    static let textCharacters = 600

    /// The catalog's entry, read tier. Its handler runs only where the session keeps no history.
    static let definition = VoiceMuxToolDefinition(
        name: name,
        description: description,
        tier: .read,
        parameters: .object(
            properties: [
                "query": .string(description: "Words to look for, such as a project, command, host or error."),
                "limit": .integer(description: "How many matches to return. Default 5.", minimum: 1, maximum: 20)
            ],
            required: ["query"]
        ),
        needsTerminal: false,
        handler: { _, _ in unkept }
    )

    static let unkept = AgentToolOutput([
        "matches": .array([]), "note": .string("No conversation history is kept on this device.")
    ])
    static let off = AgentToolOutput([
        "matches": .array([]),
        "note": .string("Remembering conversations is off in Settings, so there is nothing to search.")
    ])

    struct Match {
        let conversation: AgentHistoryConversation
        let turn: AgentHistoryTurn
    }

    private struct Scored {
        let score: Int
        let index: Int
        let match: Match
    }

    /// The turns that contain the most of `query`'s words (case and accents ignored), then the newest; at most
    /// `limit`. A turn's tool targets and its session count as its words.
    static func matches(in history: AgentHistory, query: String, limit: Int) -> [Match] {
        let words = words(of: query)
        let scored = history.conversations.flatMap { conversation in
            conversation.turns.map { Match(conversation: conversation, turn: $0) }
        }.enumerated().compactMap { index, match -> Scored? in
            let turn = match.turn
            let haystack = ([turn.text, match.conversation.session ?? ""] + turn.targets).joined(separator: " ")
            let score = words.filter {
                haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }.count
            return score == 0 ? nil : Scored(score: score, index: index, match: match)
        }
        return scored.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.match.turn.time != $1.match.turn.time { return $0.match.turn.time > $1.match.turn.time }
            return $0.index < $1.index
        }.prefix(limit).map(\.match)
    }

    /// The tool's answer to `arguments` (`query`, `limit`). Throws on a query without a word or a limit out of range.
    static func output(
        _ history: AgentHistory, arguments: Data, now: Date, calendar: Calendar = .current
    ) throws -> AgentToolOutput {
        let args = try AgentToolArguments(arguments)
        let query = try args.string("query")
        let limit = try args.int("limit", default: defaultLimit, in: limits)
        guard !words(of: query).isEmpty else { throw AgentControlError.failed("Give a word or two to search for.") }
        let found = matches(in: history, query: query, limit: limit)
        VoiceMuxLog.info(.agent, "history.recalled", ["matches": found.count])
        var object: [String: JSONValue] = ["matches": .array(found.map { entry($0, now: now, calendar: calendar) })]
        if found.isEmpty { object["note"] = .string("Nothing from the last 7 days matches. Try other words.") }
        return AgentToolOutput(object)
    }

    private static func entry(_ match: Match, now: Date, calendar: Calendar) -> JSONValue {
        let turn = match.turn
        var object: [String: JSONValue] = [
            "when": .string(AgentHistoryMemory.when(turn.time, now: now, calendar: calendar)),
            "speaker": .string(turn.kind.rawValue),
            "text": .string(turn.text.count > textCharacters ? turn.text.prefix(textCharacters) + "…" : turn.text)
        ]
        if let session = match.conversation.session { object["session"] = .string(session) }
        if let server = match.conversation.server { object["server"] = .string(server) }
        if turn.kind == .tool {
            object["targets"] = .array(turn.targets.map(JSONValue.string))
            if let outcome = turn.outcome { object["outcome"] = .string(outcome) }
        }
        return .object(object)
    }

    /// The words of `query` worth searching for: runs of letters, digits and `%_-.`, two characters or longer.
    private static func words(of query: String) -> [String] {
        let separators = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "%_-.")).inverted
        return query.components(separatedBy: separators).filter { $0.count >= 2 }
    }
}
