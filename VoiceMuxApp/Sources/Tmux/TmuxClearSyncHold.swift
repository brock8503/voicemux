import Foundation

/// Keeps a cleared pane's synchronized update (DEC mode 2026) open until main has heard of its clear, so no frame
/// of the cleared pane is drawn before main holds the frame and puts a scrolled-up place back.
///
/// `TmuxClearWakeHolds` withholds only the wakes the controller makes. Main wakes a pane's renderer itself at every
/// move of a drag or a coast, and a wake asked for before the clear is fed draws after it: Ghostty has moved the
/// scrolled-up viewport to the bottom when the clear emptied the history, so the renderer drew the pane's bottom for
/// a frame before main heard of the clear. Ghostty's renderer draws nothing new while the pane's synchronized
/// output is on, whatever woke it, so the hold keeps it on: the controller opens an update before feeding a chunk
/// that clears a pane (when the chunk starts a line, `TmuxSessionController.openClearSyncHolds`), and while the
/// pane's clear wake is held, the program's own ends of updates (`ESC[?2026l`) in its lines are fed as starts
/// (`ESC[?2026h`), the same length, so nothing else in the chunk moves. When the hold ends the controller ends the
/// update (`ghostty_tmux_client_end_render_hold`), unless the program is inside one of its own, which its next end
/// closes; main hears of an end of the program's only when the program ended one under the hold. It reads the raw
/// chunk, so a command reply line shaped like a held pane's `%output` line (a capture that shows tmux's own
/// protocol) can have its ends of updates fed as starts too.
///
/// Runs on the controller's writer queue.
struct TmuxClearSyncHold {
    /// tmux's escaping of the start of a mode-2026 set or reset; the next byte is `h` or `l`.
    static let modePrefix = Array(#"\033[?2026"#.utf8)
    private static let set = UInt8(ascii: "h")
    private static let reset = UInt8(ascii: "l")
    private static let newline = UInt8(ascii: "\n")

    /// The panes held, and what each one's program did with its updates since the hold began.
    private var held: [TmuxPaneID: Program] = [:]
    /// The start of the line the last chunk left unfinished, until its header is read.
    private var lineStart: [UInt8] = []
    /// The unfinished line's pane, once its header is read.
    private var linePane: TmuxPaneID?
    /// The last bytes of the unfinished line, for a sequence the chunks split.
    private var lineEnd: [UInt8] = []

    var heldPanes: Set<TmuxPaneID> { Set(held.keys) }

    /// What a held pane's program did with its updates under the hold, by its last mode-2026 sequence since it began.
    enum Program: Equatable {
        /// Nothing: the update is only the controller's.
        case quiet
        /// It ended one, fed as a start: the hold's end is the program's end too.
        case ended
        /// It is inside one of its own, which its next end closes.
        case open
    }

    /// `panes` are cleared by the chunk about to be fed: their updates stay open until `release(_:)`.
    mutating func hold(_ panes: [TmuxPaneID]) {
        for pane in panes where held[pane] == nil { held[pane] = .quiet }
    }

    /// Feeds held panes' ends of updates as starts in `chunk`, and follows the lines it leaves unfinished.
    mutating func rewrite(_ chunk: inout Data) {
        guard !held.isEmpty else {
            chunk.withUnsafeBytes { follow(lines: $0) }
            return
        }
        chunk.withUnsafeMutableBytes { bytes in
            var start = 0
            while start <= bytes.count {
                var end = start
                while end < bytes.count, bytes[end] != Self.newline { end += 1 }
                let continues = start == 0
                let header = bytes[start..<min(end, start + TmuxClearScanner.tailLimit)]
                let pane = continues
                    ? linePane ?? TmuxClearScanner.pane(header: lineStart + header)
                    : TmuxClearScanner.pane(header: header)
                if let pane, held[pane] != nil {
                    rewrite(bytes, from: start, to: end, pane: pane, carried: continues ? lineEnd : [])
                }
                start = end + 1
            }
            follow(lines: UnsafeRawBufferPointer(bytes))
        }
    }

    /// The hold on `pane` ended: what its program did under it, nil with no hold. The controller ends the update
    /// unless the program's is `open`, and tells main of an end of the program's only when it `ended` one.
    mutating func release(_ pane: TmuxPaneID) -> Program? {
        held.removeValue(forKey: pane)
    }

    /// `pane` went, or with nil the session ended: nothing is held for it.
    mutating func forget(_ pane: TmuxPaneID? = nil) {
        guard let pane else {
            held.removeAll()
            return
        }
        held.removeValue(forKey: pane)
    }

    /// The mode-2026 sequences in `pane`'s line between `start` and `end`, one the chunk before began included.
    private mutating func rewrite(
        _ bytes: UnsafeMutableRawBufferPointer, from start: Int, to end: Int, pane: TmuxPaneID, carried: [UInt8]
    ) {
        let prefix = Self.modePrefix
        // A sequence the chunk before began: its last byte is in this chunk.
        if !carried.isEmpty {
            let seam = carried + bytes[start..<min(end, start + prefix.count)]
            for offset in 0..<carried.count where offset + prefix.count < seam.count
                && offset + prefix.count >= carried.count
                && Array(seam[offset..<offset + prefix.count]) == prefix {
                take(bytes, at: start + offset + prefix.count - carried.count, pane: pane)
            }
        }
        var index = start
        while index + prefix.count < end {
            if bytes[index] == prefix[0], prefix.indices.allSatisfy({ bytes[index + $0] == prefix[$0] }) {
                take(bytes, at: index + prefix.count, pane: pane)
                index += prefix.count + 1
            } else {
                index += 1
            }
        }
    }

    private mutating func take(_ bytes: UnsafeMutableRawBufferPointer, at last: Int, pane: TmuxPaneID) {
        switch bytes[last] {
        case Self.set:
            held[pane] = .open
        case Self.reset:
            bytes[last] = Self.set
            held[pane] = .ended
        default:
            break
        }
    }

    /// Keeps what a sequence or a header split across chunks needs of the line `bytes` leaves unfinished.
    private mutating func follow(lines bytes: UnsafeRawBufferPointer) {
        let keep = Self.modePrefix.count
        var index = bytes.count - 1
        while index >= 0, bytes[index] != Self.newline { index -= 1 }
        if index >= 0 {
            let rest = bytes[(index + 1)...]
            lineStart = Array(rest.prefix(TmuxClearScanner.tailLimit))
            linePane = TmuxClearScanner.pane(header: lineStart)
            lineEnd = Array(rest.suffix(keep))
            return
        }
        if linePane == nil {
            lineStart = Array((lineStart + bytes).prefix(TmuxClearScanner.tailLimit))
            linePane = TmuxClearScanner.pane(header: lineStart)
        }
        lineEnd = Array((lineEnd + bytes).suffix(keep))
    }
}
