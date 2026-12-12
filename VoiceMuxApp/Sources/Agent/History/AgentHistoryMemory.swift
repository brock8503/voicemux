import Foundation

/// What a new conversation is told of earlier ones, right after the style instruction: the running summary, then
/// the recent turns it doesn't cover, newest last, each conversation headed with when and where it was. Under
/// `budget` tokens and `maxTurns` turns, dropping the oldest turns first; nil when there is nothing to tell.
enum AgentHistoryMemory {
    static let heading = "Memory from earlier conversations:"

    static func text(
        _ history: AgentHistory, now: Date, calendar: Calendar = .current, budget: Int = 2000, maxTurns: Int = 20
    ) -> String? {
        let summary = history.compaction.map { "Summary of older conversations:\n\($0.summary)" }
        let start = history.summarizedEnd
        var recent = Array(history.turns[start...].suffix(maxTurns))
        var text = render(summary: summary, recent: recent, in: history, now: now, calendar: calendar)
        while let current = text, AgentHistoryText.tokens(current) > budget, !recent.isEmpty {
            recent.removeFirst()
            text = render(summary: summary, recent: recent, in: history, now: now, calendar: calendar)
        }
        return text
    }

    private static func render(
        summary: String?, recent: [AgentHistoryTurn], in history: AgentHistory, now: Date, calendar: Calendar
    ) -> String? {
        guard summary != nil || !recent.isEmpty else { return nil }
        var parts = [heading]
        if let summary { parts.append(summary) }
        if !recent.isEmpty {
            let ids = Set(recent.map(\.id))
            let groups = history.conversations.compactMap { conversation -> String? in
                let turns = conversation.turns.filter { ids.contains($0.id) }
                guard let first = turns.first else { return nil }
                let place = conversation.session.map { "session \($0)" } ?? "Home"
                let header = "\(when(first.time, now: now, calendar: calendar)), \(place):"
                return header + "\n" + AgentHistoryText.serialize(turns)
            }
            parts.append("Recent turns, newest last:\n" + groups.joined(separator: "\n\n"))
        }
        return parts.joined(separator: "\n\n")
    }

    /// "Earlier today 14:02", "Yesterday 09:10", or the weekday and time within the week, else the date.
    static func when(_ date: Date, now: Date, calendar: Calendar) -> String {
        let time = date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: calendar.timeZone)
            .locale(Locale(identifier: "en_GB")))
        if calendar.isDate(date, inSameDayAs: now) { return "Earlier today \(time)" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday \(time)"
        }
        var style = Date.FormatStyle(timeZone: calendar.timeZone).locale(Locale(identifier: "en_GB"))
        style = now.timeIntervalSince(date) < 7 * 24 * 60 * 60 ? style.weekday(.wide) : style.day().month(.abbreviated)
        return "\(date.formatted(style)) \(time)"
    }
}
