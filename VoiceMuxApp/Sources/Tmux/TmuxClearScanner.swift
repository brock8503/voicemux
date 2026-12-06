import Foundation

/// Finds the full clears in tmux's control-mode output, before it is fed, so a pane on screen can hold the frame
/// it shows over the reprint that follows (`TerminalPaneRenderer.noteCleared`).
///
/// A full clear is Ink's before a reprint (Claude Code's, say): an erase of the history (`ESC[3J`), or an erase of
/// the screen next to a cursor home (`ESC[2J ESC[H`, in either order). The erase and the home count only side by
/// side, not anywhere in the same line: a deliberate narrowing, which the fork's clear count will match later.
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
/// client attached (a program already running then) is known from tmux instead (`seedAlternateScreens`); until tmux
/// has answered for a pane the controller marked (`awaitSeed`), its clears don't count, so vim's repaint at attach
/// isn't taken for Ink's. Never by the program's name.
///
/// Each chunk is searched with `memmem`; the line a match is on is read only then. Used on the controller's queue.
struct TmuxClearScanner {
    enum Event: Equatable {
        case clear
        /// The pane went to (true) or left its alternate screen.
        case alternateScreen(Bool)
    }

    /// The sequences, as tmux escapes them.
    static let patterns: [[UInt8]] = [#"\033[3J"#, #"\033[2J\033[H"#, #"\033[H\033[2J"#].map { Array($0.utf8) }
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
    /// Panes whose screen isn't known yet: new to the client, with no word from tmux nor a switch in their output.
    private var awaitingSeed: Set<TmuxPaneID> = []
    /// The panes the last scan found a clear for on their alternate screen, which it didn't count.
    private(set) var clearsOnAlternateScreen: [TmuxPaneID] = []
    /// The panes the last scan found a clear for before their screen was known, which it didn't count.
    private(set) var clearsAwaitingSeed: [TmuxPaneID] = []

    /// Panes new to the client: their clears wait for tmux's word on their screen, or a switch in their output.
    mutating func awaitSeed(_ panes: some Sequence<TmuxPaneID>) {
        for pane in panes where !switchedPanes.contains(pane) { awaitingSeed.insert(pane) }
    }

    /// tmux's word on panes' screens (`#{alternate_on}`, `TmuxAlternateScreenMonitor.onAnswer`), taken for the panes
    /// whose output hasn't switched screens: a program already running when the client attached.
    mutating func seedAlternateScreens(_ flags: [TmuxPaneID: Bool]) {
        for (pane, isOn) in flags {
            if isOn { seededPanes.insert(pane) } else { seededPanes.remove(pane) }
            guard !switchedPanes.contains(pane) else { continue }
            if isOn { alternatePanes.insert(pane) } else { alternatePanes.remove(pane) }
        }
        awaitingSeed.subtract(flags.keys)
    }

    /// tmux paused the pane and dropped its output until the recapture, a switch of screens among it: what the
    /// output showed no longer holds, and tmux's word (asked again after a pause) decides from here.
    mutating func followTmux(_ pane: TmuxPaneID) {
        switchedPanes.remove(pane)
        if seededPanes.contains(pane) { alternatePanes.insert(pane) } else { alternatePanes.remove(pane) }
    }

    /// A pane that's gone.
    mutating func forget(_ pane: TmuxPaneID) {
        alternatePanes.remove(pane)
        switchedPanes.remove(pane)
        seededPanes.remove(pane)
        awaitingSeed.remove(pane)
    }

    /// The panes `chunk` clears, each once, in the order their clears come.
    mutating func scan(_ chunk: Data) -> [TmuxPaneID] {
        chunk.withUnsafeBytes { scan($0) }
    }

    mutating func scan(_ chunk: UnsafeRawBufferPointer) -> [TmuxPaneID] {
        var found: [(offset: Int, pane: TmuxPaneID, event: Event)] = []
        if !tail.isEmpty, !chunk.isEmpty {
            // A sequence the chunks split: it starts in the tail and ends in this chunk. One wholly in the tail was
            // found with the chunk before.
            let seam = tail + chunk.prefix(Self.longestPattern - 1)
            seam.withUnsafeBytes { seam in
                for (pattern, event) in Self.events {
                    for at in Self.matches(of: pattern, in: seam) where at < tail.count && at + pattern.count > tail.count {
                        if let pane = tailLinePane(before: []) { found.append((at - tail.count, pane, event)) }
                    }
                }
            }
        }
        for (pattern, event) in Self.events {
            for at in Self.matches(of: pattern, in: chunk) {
                if let pane = pane(ofLineAt: at, in: chunk) { found.append((at, pane, event)) }
            }
        }
        keepUnfinishedLine(of: chunk)

        var panes: [TmuxPaneID] = []
        clearsOnAlternateScreen = []
        clearsAwaitingSeed = []
        for hit in found.sorted(by: { $0.offset < $1.offset }) {
            switch hit.event {
            case .alternateScreen(let isOn):
                if isOn { alternatePanes.insert(hit.pane) } else { alternatePanes.remove(hit.pane) }
                switchedPanes.insert(hit.pane)
                awaitingSeed.remove(hit.pane)
            case .clear:
                if awaitingSeed.contains(hit.pane) {
                    if !clearsAwaitingSeed.contains(hit.pane) { clearsAwaitingSeed.append(hit.pane) }
                    continue
                }
                if alternatePanes.contains(hit.pane) {
                    if !clearsOnAlternateScreen.contains(hit.pane) { clearsOnAlternateScreen.append(hit.pane) }
                    continue
                }
                if !panes.contains(hit.pane) { panes.append(hit.pane) }
            }
        }
        return panes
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
