import Foundation

/// Finds tmux's `%window-close @<window>` notifications in its control-mode output, before it is fed. tmux sends it
/// when a window of the attached session closes (its last pane too), and when a window it still links here loses
/// another link (tmux 3.8's `move-window`). GhosttyKit's client leaves the line alone, so the controller has the
/// windows listed again, which drops a closed window and keeps a moved one.
///
/// The transport's chunks split lines anywhere: the scanner keeps the start of the line a chunk left unfinished, at
/// most `lineLimit` bytes, and reads a line only once it ends. Used on the controller's queue.
struct TmuxWindowCloseScanner {
    /// How much of a line is kept: more than the longest window-close line.
    static let lineLimit = 40
    private static let prefix = Array("%window-close @".utf8)
    private static let newline = UInt8(ascii: "\n")

    /// The start of the line the last chunk left unfinished.
    private var line: [UInt8] = []

    /// The windows `chunk`'s ended lines close, in order.
    mutating func scan(_ chunk: Data) -> [TmuxWindowID] {
        chunk.withUnsafeBytes { scan($0) }
    }

    mutating func scan(_ chunk: UnsafeRawBufferPointer) -> [TmuxWindowID] {
        guard let base = chunk.baseAddress, !chunk.isEmpty else { return [] }
        var windows: [TmuxWindowID] = []
        var start = 0
        while start < chunk.count {
            let found = memchr(base + start, Int32(Self.newline), chunk.count - start)
            let end = found.map { base.distance(to: UnsafeRawPointer($0)) } ?? chunk.count
            let room = Self.lineLimit - line.count
            if room > 0 { line.append(contentsOf: chunk[start..<min(end, start + room)]) }
            guard found != nil else { break }
            if let window = Self.closedWindow(line) { windows.append(window) }
            line.removeAll(keepingCapacity: true)
            start = end + 1
        }
        return windows
    }

    /// The window a whole `%window-close @<window>` line names, its line end taken off; nil for any other line.
    static func closedWindow(_ line: [UInt8]) -> TmuxWindowID? {
        guard line.count > prefix.count, line.starts(with: prefix) else { return nil }
        var digits = line[prefix.count...]
        if digits.last == UInt8(ascii: "\r") { digits = digits.dropLast() }
        guard !digits.isEmpty, digits.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }),
              let value = UInt64(String(decoding: digits, as: UTF8.self))
        else { return nil }
        return TmuxWindowID(rawValue: value)
    }
}
