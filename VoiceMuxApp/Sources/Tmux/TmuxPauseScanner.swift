import Foundation

/// Finds tmux's `%pause %<pane>` notifications in its control-mode output, before it is fed. tmux pauses a pane whose
/// output this client fell behind on, and the client recaptures the pane, which can rewrite its history in place,
/// at the same length when tmux's history is full; a held scroll place then has to search again
/// (`GhosttyManagedSurface.noteHistoryRewritten`). It finds tmux's `%continue %<pane>` too, which ends the pause, and
/// which the client's recapture ends with: until then a switch's hold over the pane shows its frame
/// (`GhosttyRedrawSettle.noteOutputPaused`).
///
/// The transport's chunks split lines anywhere: the scanner keeps the start of the line a chunk left unfinished, at
/// most `lineLimit` bytes, and reads a line only once it ends. Used on the controller's queue.
struct TmuxPauseScanner {
    /// How much of a line is kept: more than the longest pause line.
    static let lineLimit = 32
    private static let prefix = Array("%pause %".utf8)
    private static let continuePrefix = Array("%continue %".utf8)
    private static let newline = UInt8(ascii: "\n")

    /// The start of the line the last chunk left unfinished.
    private var line: [UInt8] = []
    /// The panes the last chunk's ended lines continue (`%continue %<pane>`), in order.
    private(set) var continued: [TmuxPaneID] = []

    /// The panes `chunk`'s ended lines pause, in order.
    mutating func scan(_ chunk: Data) -> [TmuxPaneID] {
        chunk.withUnsafeBytes { scan($0) }
    }

    mutating func scan(_ chunk: UnsafeRawBufferPointer) -> [TmuxPaneID] {
        continued = []
        guard let base = chunk.baseAddress, !chunk.isEmpty else { return [] }
        var panes: [TmuxPaneID] = []
        var start = 0
        while start < chunk.count {
            let found = memchr(base + start, Int32(Self.newline), chunk.count - start)
            let end = found.map { base.distance(to: UnsafeRawPointer($0)) } ?? chunk.count
            let room = Self.lineLimit - line.count
            if room > 0 { line.append(contentsOf: chunk[start..<min(end, start + room)]) }
            guard found != nil else { break }
            if let pane = Self.pausedPane(line) {
                panes.append(pane)
            } else if let pane = Self.pane(in: line, after: Self.continuePrefix) {
                continued.append(pane)
            }
            line.removeAll(keepingCapacity: true)
            start = end + 1
        }
        return panes
    }

    /// The pane a whole `%pause %<pane>` line names, its line end taken off; nil for any other line.
    static func pausedPane(_ line: [UInt8]) -> TmuxPaneID? {
        pane(in: line, after: prefix)
    }

    /// The pane a whole line of `prefix` and a pane number names, its line end taken off; nil for any other line.
    private static func pane(in line: [UInt8], after prefix: [UInt8]) -> TmuxPaneID? {
        guard line.count > prefix.count, line.starts(with: prefix) else { return nil }
        var digits = line[prefix.count...]
        if digits.last == UInt8(ascii: "\r") { digits = digits.dropLast() }
        guard !digits.isEmpty, digits.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }),
              let value = UInt64(String(decoding: digits, as: UTF8.self))
        else { return nil }
        return TmuxPaneID(rawValue: value)
    }
}
