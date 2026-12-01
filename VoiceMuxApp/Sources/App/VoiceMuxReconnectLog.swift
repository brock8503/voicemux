import Foundation

/// A user-facing diagnostic, in Release too: the last reconnect-related events, so a reconnect that went wrong on
/// a device can be described by copying them from Settings. It records only what happened and when: event names,
/// lifecycle phases, states, sources, failure kinds and short session tags. Never terminal content, server
/// names, hosts, usernames or messages, which can carry those.
final class VoiceMuxReconnectLog: @unchecked Sendable {
    struct Entry: Equatable, Sendable {
        let date: Date
        let event: String
        let fields: [(String, String)]

        static func == (lhs: Entry, rhs: Entry) -> Bool {
            lhs.date == rhs.date && lhs.event == rhs.event
                && lhs.fields.map(\.0) == rhs.fields.map(\.0) && lhs.fields.map(\.1) == rhs.fields.map(\.1)
        }
    }

    static let shared = VoiceMuxReconnectLog()

    let capacity: Int
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var buffer: [Entry] = []
    private var next = 0

    init(capacity: Int = 100, now: @escaping @Sendable () -> Date = { Date() }) {
        precondition(capacity > 0)
        self.capacity = capacity
        self.now = now
    }

    func record(_ event: String, _ fields: [(String, String)] = []) {
        let entry = Entry(date: now(), event: event, fields: fields)
        lock.withLock {
            if buffer.count < capacity {
                buffer.append(entry)
            } else {
                buffer[next] = entry
            }
            next = (next + 1) % capacity
        }
    }

    /// Oldest first.
    var entries: [Entry] {
        lock.withLock {
            buffer.count < capacity ? buffer : Array(buffer[next...] + buffer[..<next])
        }
    }

    /// One line per event, oldest first, for the pasteboard.
    func formatted() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let lines = entries.map { entry in
            ([formatter.string(from: entry.date), entry.event] + entry.fields.map { "\($0.0)=\($0.1)" })
                .joined(separator: " ")
        }
        return (["VoiceMux reconnect log (\(lines.count) events)"] + lines).joined(separator: "\n")
    }

    /// A short, stable tag for a session, so its events can be told apart without naming it.
    static func sessionTag(_ id: UUID) -> String {
        String(id.uuidString.prefix(8))
    }
}
