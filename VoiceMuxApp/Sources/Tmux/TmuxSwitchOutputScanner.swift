import Foundation

/// Finds, in tmux's control-mode output before it is fed, the first output of a pane after tmux made it its window's
/// active pane (`%window-pane-changed`), so a switch's hold over the pane knows when its program began to redraw
/// (`GhosttyRedrawSettle.noteProgramOutput`).
///
/// A zoomed window's hidden pane keeps its split width; the switch to it makes tmux resize it, and its program then
/// redraws for the size. On the way the client recaptures the pane, whose reply changes its terminal too but comes in
/// a command's block, not in `%output`: only the program's own output, after the switch's notification, counts.
///
/// The watch is on one pane, the last one made active, until its output. A notification or header counts only at a
/// line's start; the transport's chunks split lines anywhere, so the start of a line a chunk left unfinished, at most
/// `tailLimit` bytes, is kept for the next. Used on the controller's queue.
struct TmuxSwitchOutputScanner {
    /// More than the longest line start read: `%window-pane-changed @<window> %<pane>` or an output header.
    static let tailLimit = 64
    private static let switchPrefix = Array("%window-pane-changed ".utf8)
    private static let newline = UInt8(ascii: "\n")

    /// The pane made active last, whose output hasn't been found since.
    private(set) var watched: TmuxPaneID?
    /// The start of the line the last chunk left unfinished; never holds a newline.
    private var tail: [UInt8] = []
    /// Whether the next chunk starts a line, or goes on with one too long for `tail` to keep.
    private var nextStartsLine = true

    /// The pane whose first output after it was made active is in `data`, if any.
    mutating func scan(_ data: Data) -> TmuxPaneID? {
        let startsLine = tail.isEmpty ? nextStartsLine : true
        // Most chunks hold neither a switch nor the watched pane's header: they are searched, not walked.
        guard mayHold(data) else {
            keepUnfinishedLine(of: data, startsLine: startsLine)
            return nil
        }
        let bytes = tail + data
        var found: TmuxPaneID?
        var offset = 0
        while offset < bytes.count {
            let end = bytes[offset...].firstIndex(of: Self.newline)
            let atLineStart = offset > 0 || startsLine
            if atLineStart {
                if end == nil, bytes.count - offset <= Self.tailLimit {
                    // An unfinished line: read once it is whole, from the kept tail, unless its header is already in.
                    if let pane = outputHeaderMatch(bytes[offset...]) { found = pane }
                    break
                }
                let line = bytes[offset..<(end ?? bytes.count)]
                if line.starts(with: Self.switchPrefix), end != nil {
                    watched = Self.switchedPane(in: line)
                } else if let pane = outputHeaderMatch(line) {
                    found = pane
                }
            }
            guard let end else { break }
            offset = end + 1
        }
        keepUnfinishedLine(of: data, startsLine: startsLine)
        return found
    }

    /// Whether `data`, after the kept tail, holds a switch's notification or the watched pane's output header anywhere.
    private func mayHold(_ data: Data) -> Bool {
        var needles = [Self.switchPrefix]
        if let watched { needles += Self.outputHeaders(of: watched) }
        let straddle = tail.isEmpty ? nil : tail + data.prefix(Self.tailLimit)
        return needles.contains { needle in
            Self.contains(needle, in: data) || straddle.map { Self.contains(needle, in: $0) } == true
        }
    }

    private static func contains(_ needle: [UInt8], in haystack: some ContiguousBytes) -> Bool {
        haystack.withUnsafeBytes { bytes in
            needle.withUnsafeBytes { needle in
                guard let base = bytes.baseAddress, let needleBase = needle.baseAddress else { return false }
                return memmem(base, bytes.count, needleBase, needle.count) != nil
            }
        }
    }

    /// The watched pane, when `line` starts with its output header; the watch ends there.
    private mutating func outputHeaderMatch(_ line: ArraySlice<UInt8>) -> TmuxPaneID? {
        guard let pane = watched else { return nil }
        guard Self.outputHeaders(of: pane).contains(where: { line.starts(with: $0) }) else { return nil }
        watched = nil
        return pane
    }

    /// How tmux starts a line of `pane`'s output.
    static func outputHeaders(of pane: TmuxPaneID) -> [[UInt8]] {
        ["%output %\(pane.rawValue) ", "%extended-output %\(pane.rawValue) "].map { Array($0.utf8) }
    }

    /// The pane `%window-pane-changed @<window> %<pane>` names.
    static func switchedPane(in line: ArraySlice<UInt8>) -> TmuxPaneID? {
        guard let percent = line.lastIndex(of: UInt8(ascii: "%")), percent > line.startIndex else { return nil }
        let digits = line[(percent + 1)...].prefix { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
        guard !digits.isEmpty, let value = UInt64(String(decoding: digits, as: UTF8.self)) else { return nil }
        return TmuxPaneID(rawValue: value)
    }

    /// Keeps the start of the line `data`, after the kept tail, leaves unfinished.
    private mutating func keepUnfinishedLine(of data: Data, startsLine: Bool) {
        if let newline = data.lastIndex(of: Self.newline) {
            let rest = data[(newline + 1)...]
            tail = rest.count <= Self.tailLimit ? Array(rest) : []
            nextStartsLine = rest.count <= Self.tailLimit
            return
        }
        // No line ends in this chunk: the kept start grows while it fits; past that the line's start was read.
        if startsLine, tail.count + data.count <= Self.tailLimit {
            tail += data
        } else {
            tail = []
            nextStartsLine = false
        }
    }
}
