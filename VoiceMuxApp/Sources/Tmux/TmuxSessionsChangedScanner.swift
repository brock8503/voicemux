import Foundation

/// Finds tmux's `%sessions-changed` notifications in its control-mode output, before it is fed. tmux sends the line to
/// every control client when any session on the server is made or killed, by anyone (tmux 3.8 sends it after a new
/// session's `%unlinked-window-add`, and before a killed one's `%unlinked-window-close`); it names no session.
/// GhosttyKit's client leaves it alone, so the app lists the server's sessions again.
///
/// The transport's chunks split lines anywhere: the scanner keeps the start of the line a chunk left unfinished, at
/// most `lineLimit` bytes, and reads a line only once it ends. Used on the controller's queue.
struct TmuxSessionsChangedScanner {
    /// How much of a line is kept: more than the notification's line.
    static let lineLimit = 24
    private static let notification = Array("%sessions-changed".utf8)
    private static let newline = UInt8(ascii: "\n")

    /// The start of the line the last chunk left unfinished.
    private var line: [UInt8] = []

    /// How many `%sessions-changed` lines `chunk` ended.
    mutating func scan(_ chunk: Data) -> Int {
        chunk.withUnsafeBytes { scan($0) }
    }

    mutating func scan(_ chunk: UnsafeRawBufferPointer) -> Int {
        guard let base = chunk.baseAddress, !chunk.isEmpty else { return 0 }
        var count = 0
        var start = 0
        while start < chunk.count {
            let found = memchr(base + start, Int32(Self.newline), chunk.count - start)
            let end = found.map { base.distance(to: UnsafeRawPointer($0)) } ?? chunk.count
            let room = Self.lineLimit - line.count
            if room > 0 { line.append(contentsOf: chunk[start..<min(end, start + room)]) }
            guard found != nil else { break }
            if Self.isNotification(line) { count += 1 }
            line.removeAll(keepingCapacity: true)
            start = end + 1
        }
        return count
    }

    /// Whether a whole line, its line end taken off, is `%sessions-changed`.
    static func isNotification(_ line: [UInt8]) -> Bool {
        var line = line[...]
        if line.last == UInt8(ascii: "\r") { line = line.dropLast() }
        return line.elementsEqual(notification)
    }
}
