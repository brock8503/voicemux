import Foundation

/// The user's saved chat history (Settings > Agent > Conversations): whole conversations kept as they ended, for the
/// user to read back. Apart from the agent's memory (`AgentHistory`): its own switch and retention, and the agent
/// never reads it. Its turns are the ones the agent's memory keeps, scrubbed the same way (`AgentHistoryConversation`).
enum AgentChatLogSettings {
    /// The `UserDefaults` key of "Save chat history".
    static let isOnKey = "agent.chatLog.isOn"
    /// The `UserDefaults` key of Keep, an `AgentChatLogRetention` raw value.
    static let retentionKey = "agent.chatLog.retention"

    static func isOn(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: isOnKey) as? Bool ?? true
    }

    static func retention(in defaults: UserDefaults = .standard) -> AgentChatLogRetention {
        defaults.string(forKey: retentionKey).flatMap(AgentChatLogRetention.init(rawValue:)) ?? .default
    }
}

/// How long the chat history keeps a conversation, counted from when it ended.
enum AgentChatLogRetention: String, CaseIterable, Codable, Sendable {
    case week
    case days30
    case days90
    case forever

    static let `default` = AgentChatLogRetention.days90

    var title: String {
        switch self {
        case .week: "1 Week"
        case .days30: "30 Days"
        case .days90: "90 Days"
        case .forever: "Forever"
        }
    }

    /// How long a conversation is kept; nil keeps it for good.
    var interval: TimeInterval? {
        let day: TimeInterval = 24 * 60 * 60
        return switch self {
        case .week: 7 * day
        case .days30: 30 * day
        case .days90: 90 * day
        case .forever: nil
        }
    }

    /// Conversations that ended before this are past keeping; nil when none are.
    func cutoff(now: Date) -> Date? {
        interval.map { now.addingTimeInterval(-$0) }
    }
}

/// A saved conversation as the list shows it, without its turns.
struct AgentChatLogEntry: Codable, Equatable, Identifiable, Sendable {
    static let firstLineLimit = 120

    let id: UUID
    let startedAt: Date
    let endedAt: Date
    /// The server, session and window on screen when it started; nil on Home.
    let server: String?
    let session: String?
    let window: String?
    /// The first thing the user said, else the agent: one line, at most `firstLineLimit` characters.
    let firstLine: String
    let turnCount: Int

    init(_ conversation: AgentChatLogConversation) {
        id = conversation.id
        startedAt = conversation.turns.startedAt
        endedAt = conversation.endedAt
        server = conversation.turns.server
        session = conversation.turns.session
        window = conversation.window
        firstLine = Self.firstLine(of: conversation.turns.turns)
        turnCount = conversation.turns.turns.count
    }

    static func firstLine(of turns: [AgentHistoryTurn]) -> String {
        let said = turns.first { $0.kind == .user } ?? turns.first { $0.kind == .agent }
        let line = said?.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count > firstLineLimit else { return trimmed }
        return String(trimmed.prefix(firstLineLimit - 1)) + "…"
    }
}

/// A saved conversation: its turns as the agent's memory would keep them, the window it started in, and when it
/// ended.
struct AgentChatLogConversation: Codable, Equatable, Sendable {
    let turns: AgentHistoryConversation
    let window: String?
    let endedAt: Date

    var id: UUID { turns.id }

    init(_ turns: AgentHistoryConversation, window: String?, endedAt: Date) {
        self.turns = turns
        self.window = window.flatMap { $0.isEmpty ? nil : $0 }
        self.endedAt = endedAt
    }
}
