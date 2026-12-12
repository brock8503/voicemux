import Foundation

/// Finds the full clears in tmux's control-mode output, before it is fed, so a pane on screen can hold the frame
/// it shows over the reprint that follows (`TerminalPaneRenderer.noteCleared`).
///
/// A full clear is Ink's before a reprint (Claude Code's, say): an erase of the history (`ESC[3J`), or an erase of
/// the screen next to a cursor home (`ESC[2J ESC[H`, in either order). A shell's `clear` inside tmux is one too:
/// tmux's terminfo spells it as a cursor home then an erase to the screen's end (`ESC[H ESC[J`, or `ESC[H ESC[0J`),
/// which blanks the screen as `ESC[H ESC[2J` does; an erase to the end from anywhere else leaves the rows above it,
/// so only that order counts. The erase and the home count only side by side, not anywhere in the same line: a
/// deliberate narrowing, which the fork's clear count will match later.
///
/// tmux sends a pane's output octal-escaped on a `%output %<pane> ` or `%extended-output %<pane> <age> : ` line, so
/// ESC is the text `\033`; a typed backslash is `\134`, so output can't spell a clear it didn't send. The
/// transport's chunks split lines, and the sequence itself, anywhere: the scanner keeps the end of the line a chunk
/// left unfinished, at most `tailLimit` bytes, and the pane that line is for when its start is further back.
///
/// A clear on a pane's alternate screen isn't one: a full-screen program (an editor, a pager) repaints that way as
/// it starts, and its screen has no history to rewrite. The scanner follows each pane's alternate screen in its
/// output, DECSET and DECRST 1049, 1047 and 47 (inside a synchronized update too), taking the switches and the clears
/// in the order they come, so in a burst the last switch wins. A pane whose output hasn't switched screens since the
/// client attached (a program already running then) is known from tmux instead (`seedAlternateScreens`). A pane is
/// taken for one on its main screen until its output or tmux says otherwise, so its clears count: an answer that is
/// late, or never comes, must not leave Claude Code's clears unheld. Never by the program's name.
///
/// After a clear on a pane's alternate screen the scanner follows the program's repaint down the pane: a cursor address
/// (`ESC[<row>;<col>H`, or `f`, or without a column) puts the cursor on its row, a line feed moves it down one. The
/// repaint is whole once the cursor reaches the pane's last two rows (tmux's height for the pane, `setPaneRows`) after
/// most of the pane's moves (`wholeRepaintMoves`): a full-screen program paints top to bottom, its status row last
/// (vim leaves its empty command row under it alone), so its screen is whole by then however the network split its
/// output. One that draws its footer first (htop, lazygit) reaches the bottom before its body and isn't taken for
/// whole there. A cursor address that the chunk's end cuts off after its row counts. Anything the scanner misses (a
/// move split across chunks, a program moving otherwise) leaves the hold to its pause (`GhosttyRedrawSettle`).
///
/// Each chunk is searched with `memmem`; the line a match is on is read only then. Used on the controller's queue.
struct TmuxClearScanner {
    enum Event: Equatable {
        case clear
        /// The pane went to (true) or left its alternate screen.
        case alternateScreen(Bool)
        /// The cursor went to this row, counted from 1.
        case row(Int)
        /// A line feed (`\012`): the cursor went down a row.
        case lineFeed
    }

    /// An event in a chunk, at `offset` in it (before 0 for one that started in the line the chunk before left), and
    /// the pane whose line it is on.
    struct Hit {
        var offset: Int
        var pane: TmuxPaneID
        var event: Event
    }

    /// The sequences, as tmux escapes them.
    static let patterns: [[UInt8]] = [
        #"\033[3J"#, #"\033[2J\033[H"#, #"\033[H\033[2J"#, #"\033[H\033[J"#, #"\033[H\033[0J"#
    ].map { Array($0.utf8) }
    /// The DEC private modes that switch to the alternate screen, set (`h`) and reset (`l`), as tmux escapes them.
    static let alternateScreenPatterns: [(pattern: [UInt8], on: Bool)] = ["1049", "1047", "47"].flatMap { mode in
        [(Array(#"\033[?\#(mode)h"#.utf8), true), (Array(#"\033[?\#(mode)l"#.utf8), false)]
    }
    private static let events: [(pattern: [UInt8], event: Event)] =
        patterns.map { ($0, .clear) } + alternateScreenPatterns.map { ($0.pattern, .alternateScreen($0.on)) }
    /// How much of an unfinished line is kept: more than the longest pattern and the longest line header.
    static let tailLimit = 64
    private static let longestPattern = events.map(\.pattern.count).max() ?? 0
    private static let headers: [[UInt8]] = ["%output %", "%extended-output %"].map { Array($0.utf8) }
    private static let newline = UInt8(ascii: "\n")

    /// The end of the line the last chunk left unfinished; never holds a newline.
    private var tail: [UInt8] = []
    /// Whether `tail` starts where its line does, so the line's header is in it.
    private var tailStartsLine = true
    /// The pane of the unfinished line, read from its header, when `tail` no longer starts it.
    private var tailPane: TmuxPaneID?
    /// The panes on their alternate screen.
    private var alternatePanes: Set<TmuxPaneID> = []
    /// Panes whose output has switched screens: the scanner follows them itself, and tmux's word doesn't move them.
    private var switchedPanes: Set<TmuxPaneID> = []
    /// tmux's last word on which panes are on their alternate screen.
    private var seededPanes: Set<TmuxPaneID> = []
    /// The panes the last scan found a clear for on their alternate screen, which it didn't count.
    private(set) var clearsOnAlternateScreen: [TmuxPaneID] = []
    /// The panes whose repaint after a clear on their alternate screen reached their bottom in the last scan.
    private(set) var repaintsReachingBottom: [TmuxPaneID] = []
    /// tmux's height for each pane, from its layout.
    private var paneRows: [TmuxPaneID: Int] = [:]
    /// Panes cleared on their alternate screen whose repaint hasn't reached their bottom yet.
    private var repaintingPanes: [TmuxPaneID: Repaint] = [:]
    /// A repaint followed down its pane: the cursor's moves since the clear, and its row, counted from 1.
    private struct Repaint {
        var moves = 0
        var row = 1
    }
    /// A repaint that has moved the cursor this many times without being whole stops being watched: the program is
    /// drawing on, not repainting.
    static let repaintMoveLimit = 4096

    /// The cursor moves since the clear after which a repaint reaching the bottom of a pane `rows` high is whole: most
    /// of the rows, so a footer drawn before the body isn't taken for the repaint's end.
    static func wholeRepaintMoves(rows: Int) -> Int {
        rows * 3 / 4
    }

    /// tmux's height for each pane, from its layout: a repaint is whole once it reaches the bottom.
    mutating func setPaneRows(_ rows: [TmuxPaneID: Int]) {
        paneRows = rows
    }

    /// tmux's word on panes' screens (`#{alternate_on}`, `TmuxAlternateScreenMonitor.onAnswer`), taken for the panes
    /// whose output hasn't switched screens: a program already running when the client attached.
    mutating func seedAlternateScreens(_ flags: [TmuxPaneID: Bool]) {
        for (pane, isOn) in flags {
            if isOn { seededPanes.insert(pane) } else { seededPanes.remove(pane) }
            guard !switchedPanes.contains(pane) else { continue }
            if isOn { alternatePanes.insert(pane) } else { alternatePanes.remove(pane) }
        }
    }

    /// tmux paused the pane and dropped its output until the recapture, a switch of screens among it: what the
    /// output showed no longer holds, and tmux's word (asked again after a pause) decides from here.
    mutating func followTmux(_ pane: TmuxPaneID) {
        switchedPanes.remove(pane)
        repaintingPanes.removeValue(forKey: pane)
        if seededPanes.contains(pane) { alternatePanes.insert(pane) } else { alternatePanes.remove(pane) }
    }

    /// A pane that's gone.
    mutating func forget(_ pane: TmuxPaneID) {
        alternatePanes.remove(pane)
        switchedPanes.remove(pane)
        seededPanes.remove(pane)
        repaintingPanes.removeValue(forKey: pane)
        paneRows.removeValue(forKey: pane)
    }

    /// The panes `chunk` clears, each once, in the order their clears come.
    mutating func scan(_ chunk: Data) -> [TmuxPaneID] {
        chunk.withUnsafeBytes { scan($0) }
    }

    mutating func scan(_ chunk: UnsafeRawBufferPointer) -> [TmuxPaneID] {
        var found = splitHits(endingIn: chunk)
        for (pattern, event) in Self.events {
            for start in Self.matches(of: pattern, in: chunk) {
                guard let pane = pane(ofLineAt: start, in: chunk) else { continue }
                found.append(Hit(offset: start, pane: pane, event: event))
            }
        }
        // The cursor's moves in the lines of the panes a repaint may be under way on: one already, or one this
        // chunk clears.
        let watched = Set(repaintingPanes.keys).union(found.compactMap { $0.event == .clear ? $0.pane : nil })
            .filter { paneRows[$0] != nil }
        if !watched.isEmpty { found += cursorMoves(in: chunk, of: watched) }
        keepUnfinishedLine(of: chunk)
        return take(found.sorted { $0.offset < $1.offset })
    }

    /// The sequences the chunks split: each starts in the tail and ends in `chunk`. One wholly in the tail was found
    /// with the chunk before.
    private func splitHits(endingIn chunk: UnsafeRawBufferPointer) -> [Hit] {
        guard !tail.isEmpty, !chunk.isEmpty else { return [] }
        var found: [Hit] = []
        let seam = tail + chunk.prefix(Self.longestPattern - 1)
        seam.withUnsafeBytes { seam in
            for (pattern, event) in Self.events {
                for start in Self.matches(of: pattern, in: seam)
                where start < tail.count && start + pattern.count > tail.count {
                    if let pane = tailLinePane(before: []) {
                        found.append(Hit(offset: start - tail.count, pane: pane, event: event))
                    }
                }
            }
        }
        return found
    }

    /// Takes a chunk's `hits` in order: the panes cleared on their main screen, each once, in the order their clears
    /// come, with the clears on an alternate screen and the repaints that reached the bottom noted.
    private mutating func take(_ hits: [Hit]) -> [TmuxPaneID] {
        var panes: [TmuxPaneID] = []
        clearsOnAlternateScreen = []
        repaintsReachingBottom = []
        for hit in hits {
            switch hit.event {
            case .alternateScreen(let isOn):
                if isOn { alternatePanes.insert(hit.pane) } else { alternatePanes.remove(hit.pane) }
                if !isOn { repaintingPanes.removeValue(forKey: hit.pane) }
                switchedPanes.insert(hit.pane)
            case .clear:
                if alternatePanes.contains(hit.pane) {
                    if !clearsOnAlternateScreen.contains(hit.pane) { clearsOnAlternateScreen.append(hit.pane) }
                    repaintingPanes[hit.pane] = Repaint()
                    continue
                }
                if !panes.contains(hit.pane) { panes.append(hit.pane) }
            case .row(let row):
                follow(hit.pane) { $0 = row }
            case .lineFeed:
                follow(hit.pane) { $0 += 1 }
            }
        }
        return panes
    }

    /// Moves `pane`'s repaint's cursor with `move`, if it is being followed, and notes the repaint whole once it
    /// reached the bottom after most of the pane's moves.
    private mutating func follow(_ pane: TmuxPaneID, _ move: (inout Int) -> Void) {
        guard var repaint = repaintingPanes[pane], let rows = paneRows[pane] else { return }
        move(&repaint.row)
        repaint.row = min(repaint.row, rows)
        repaint.moves += 1
        if repaint.row >= rows - 1, repaint.moves >= Self.wholeRepaintMoves(rows: rows) {
            repaintingPanes.removeValue(forKey: pane)
            repaintsReachingBottom.append(pane)
        } else if repaint.moves >= Self.repaintMoveLimit {
            repaintingPanes.removeValue(forKey: pane)
        } else {
            repaintingPanes[pane] = repaint
        }
    }

    /// The pane of the line `offset` is on: read from the line's header when the line starts in `chunk`, else the
    /// unfinished line's.
    private func pane(ofLineAt offset: Int, in chunk: UnsafeRawBufferPointer) -> TmuxPaneID? {
        if let newline = Self.lastNewline(in: chunk, before: offset) {
            return Self.pane(header: chunk[(newline + 1)..<min(offset, newline + 1 + Self.tailLimit)])
        }
        return tailLinePane(before: Array(chunk.prefix(min(offset, Self.tailLimit))))
    }

    /// The unfinished line's pane, with `start`, the chunk's start, after the tail.
    private func tailLinePane(before start: [UInt8]) -> TmuxPaneID? {
        tailStartsLine ? Self.pane(header: tail + start) : tailPane
    }

    private mutating func keepUnfinishedLine(of chunk: UnsafeRawBufferPointer) {
        if let newline = Self.lastNewline(in: chunk, before: chunk.count) {
            let rest = chunk[(newline + 1)...]
            if rest.count <= Self.tailLimit {
                tail = Array(rest)
                tailStartsLine = true
                tailPane = nil
            } else {
                tailPane = Self.pane(header: rest.prefix(Self.tailLimit))
                tailStartsLine = false
                tail = Array(rest.suffix(Self.tailLimit))
            }
            return
        }
        if tailStartsLine {
            if tail.count + chunk.count <= Self.tailLimit {
                tail += chunk
                return
            }
            tailPane = Self.pane(header: tail + chunk.prefix(Self.tailLimit))
            tailStartsLine = false
        }
        tail = chunk.count >= Self.tailLimit
            ? Array(chunk.suffix(Self.tailLimit))
            : Array((tail + chunk).suffix(Self.tailLimit))
    }
}

// Reading tmux's escaped bytes: a line's pane, the cursor's moves, and where a sequence or a newline is.
extension TmuxClearScanner {
    /// The pane a line starting with `line` is for: `%output %<pane> ` or `%extended-output %<pane> `.
    static func pane(header line: some Collection<UInt8>) -> TmuxPaneID? {
        let bytes = Array(line.prefix(tailLimit))
        guard let header = headers.first(where: { bytes.starts(with: $0) }) else { return nil }
        var value: UInt64 = 0
        var digits = 0
        for byte in bytes[header.count...] {
            if byte == UInt8(ascii: " ") { return digits > 0 ? TmuxPaneID(rawValue: value) : nil }
            guard (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte), digits < 19 else { return nil }
            value = value * 10 + UInt64(byte - UInt8(ascii: "0"))
            digits += 1
        }
        return nil
    }

    /// The cursor addresses (`ESC[<row>;<col>H`, or `f`, or without a column) and line feeds in the lines of
    /// `panes` in `chunk`, each line walked once. An address the chunk's end cuts off after its row counts.
    private func cursorMoves(in chunk: UnsafeRawBufferPointer, of panes: Set<TmuxPaneID>) -> [Hit] {
        var moves: [Hit] = []
        var lineStart = 0
        while lineStart < chunk.count {
            var lineEnd = lineStart
            while lineEnd < chunk.count, chunk[lineEnd] != Self.newline { lineEnd += 1 }
            // Read past the header, which a line starting in this chunk has in its first bytes.
            if let pane = pane(ofLineAt: min(lineStart + Self.tailLimit, lineEnd), in: chunk), panes.contains(pane) {
                for (offset, event) in Self.cursorMoves(in: chunk, from: lineStart, to: lineEnd) {
                    moves.append(Hit(offset: offset, pane: pane, event: event))
                }
            }
            lineStart = lineEnd + 1
        }
        return moves
    }

    private static let backslash = UInt8(ascii: "\\")
    private static let escape = Array("033[".utf8)
    private static let lineFeedEscape = Array("012".utf8)

    private static func cursorMoves(
        in buffer: UnsafeRawBufferPointer, from start: Int, to end: Int
    ) -> [(offset: Int, event: Event)] {
        var moves: [(offset: Int, event: Event)] = []
        func has(_ bytes: [UInt8], at index: Int) -> Bool {
            index + bytes.count <= end && bytes.indices.allSatisfy { buffer[index + $0] == bytes[$0] }
        }
        func number(from index: inout Int) -> Int? {
            var value = 0
            var digits = 0
            while index < end, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(buffer[index]), digits < 6 {
                value = value * 10 + Int(buffer[index] - UInt8(ascii: "0"))
                digits += 1
                index += 1
            }
            return digits > 0 ? value : nil
        }
        var index = start
        while index < end {
            guard buffer[index] == backslash else {
                index += 1
                continue
            }
            let start = index
            if has(lineFeedEscape, at: index + 1) {
                moves.append((start, .lineFeed))
                index += 1 + lineFeedEscape.count
                continue
            }
            guard has(escape, at: index + 1) else {
                index += 1
                continue
            }
            index += 1 + escape.count
            let row = number(from: &index) ?? 1
            if index < end, buffer[index] == UInt8(ascii: ";") {
                index += 1
                _ = number(from: &index)
            }
            if index >= end || buffer[index] == UInt8(ascii: "H") || buffer[index] == UInt8(ascii: "f") {
                moves.append((start, .row(row)))
            }
        }
        return moves
    }

    private static func matches(of pattern: [UInt8], in buffer: UnsafeRawBufferPointer) -> [Int] {
        guard let base = buffer.baseAddress else { return [] }
        var offsets: [Int] = []
        var from = 0
        pattern.withUnsafeBytes { pattern in
            while from < buffer.count,
                  let hit = memmem(base + from, buffer.count - from, pattern.baseAddress, pattern.count) {
                let offset = base.distance(to: UnsafeRawPointer(hit))
                offsets.append(offset)
                from = offset + 1
            }
        }
        return offsets
    }

    /// Darwin's libc has no `memrchr`; a chunk mostly ends on a newline, so this backward scan is short.
    private static func lastNewline(in buffer: UnsafeRawBufferPointer, before end: Int) -> Int? {
        var index = end - 1
        while index >= 0 {
            if buffer[index] == newline { return index }
            index -= 1
        }
        return nil
    }
}
