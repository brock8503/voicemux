import Foundation

/// Takes another program's escape sequences out of a pane's tmux passthroughs before the stream is fed.
///
/// A program in tmux that sends a kitty picture wraps each chunk as `ESC P tmux; <inner, ESCs doubled> ESC \`. When
/// another program writes to the same pane (Claude Code drawing its frames while `kitty-img` uploads), its bytes can
/// land inside a chunk. Its sequences then arrive with a single ESC: a CSI's bytes garble the picture's data, and an
/// OSC 8 link or a title ended by `ESC \` ends the passthrough there, so the rest of the chunk shows as base64 text.
///
/// Inside a passthrough, a single ESC (not doubled, not the end) starts such a sequence: it is read to its end (a
/// CSI to its final byte, an OSC to BEL or `ESC \`, a string to `ESC \`, any other to its final byte) and taken out,
/// with the program's text after it: all of it up to the program's next sequence when that is near (the same write:
/// an uploader writes a kilobyte or so at a time), otherwise through the last byte a kitty payload
/// (`[A-Za-z0-9+/=]`) never has.
/// What was taken out is fed as the pane's own output right after the passthrough ends, so the program's frame still
/// draws, a chunk later. A program's text made only of a payload's characters can't be told apart and stays.
///
/// Works on the control-mode stream: whole lines, each `%output` or `%extended-output` payload unescaped, filtered
/// with its pane's state (a passthrough goes on over many lines) and escaped again; every other line, and every
/// line nothing was taken from, goes on as it came. A line is held until its end arrives, as tmux's client reads it.
struct TmuxPassthroughFilter {
    /// What was taken out of a pane's passthroughs: sequences and bytes, for the log.
    struct Cuts: Equatable, Sendable {
        var sequences = 0
        var bytes = 0
    }

    /// Bytes held for one pane past this are dropped, not kept: a passthrough that never ends. They were counted
    /// in the cuts when they were taken out.
    static let heldLimit = 1 << 20
    /// A foreign sequence longer than this is taken as ended.
    static let sequenceLimit = 4096
    /// Bytes between two foreign sequences shorter than this are the program's own, whatever they are.
    static let sameWriteGap = 512
    /// Bytes after a foreign sequence past this are decided without waiting for what follows.
    static let gapLimit = 4096

    private static let esc: UInt8 = 0x1B
    private static let bel: UInt8 = 0x07
    private static let backslash = UInt8(ascii: "\\")
    private static let newline = UInt8(ascii: "\n")
    private static let prefix = Array("Ptmux;".utf8)

    private enum Kind { case csi, osc, string, escape }

    private enum State: Equatable {
        case ground
        /// `matched` bytes of `Ptmux;` after an ESC.
        case prefix(Int)
        case inner
        /// An ESC inside a passthrough, not yet fed: doubled, the end, or another program's.
        case innerEscape
        case foreign(Kind)
        /// An ESC inside an OSC or a string: `ESC \` ends it.
        case foreignEscape(Kind)
        /// After another program's sequence: its text, or the payload again.
        case afterForeign
        /// An ESC after another program's sequence and the bytes since.
        case gapEscape
    }

    private struct Pane {
        var state: State = .ground
        /// The sequence being read.
        var sequence: [UInt8] = []
        /// Bytes after a foreign sequence, until it's known which are the program's.
        var gap: [UInt8] = []
        /// What was taken out, fed once the passthrough ends.
        var held: [UInt8] = []
    }

    private var partial: [UInt8] = []
    /// The longest line the last `filter` call finished, newline included, in bytes: a line begun in earlier chunks
    /// counts whole there, as it is read whole there. For a slow apply's log (`FeedStages`).
    private(set) var longestLineInLastChunk = 0
    private var panes: [TmuxPaneID: Pane] = [:]
    /// What was taken out of each pane since `takeCuts`.
    private var cuts: [TmuxPaneID: Cuts] = [:]

    /// `chunk`'s whole lines, filtered, after any line an earlier chunk began.
    mutating func filter(_ chunk: Data) -> Data {
        longestLineInLastChunk = 0
        guard !chunk.isEmpty else { return Data() }
        var output = Data()
        output.reserveCapacity(chunk.count)
        chunk.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var start = 0
            while start < bytes.count {
                guard let newline = bytes[start...].firstIndex(of: Self.newline) else {
                    partial.append(contentsOf: bytes[start...])
                    return
                }
                longestLineInLastChunk = max(longestLineInLastChunk, partial.count + newline + 1 - start)
                if partial.isEmpty {
                    filterLine(UnsafeRawBufferPointer(rebasing: bytes[start...newline]), into: &output)
                } else {
                    partial.append(contentsOf: bytes[start...newline])
                    let line = partial
                    partial.removeAll(keepingCapacity: true)
                    line.withUnsafeBytes { filterLine($0, into: &output) }
                }
                start = newline + 1
            }
        }
        return output
    }

    /// Forgets a pane: it closed, or tmux dropped its output (a pause) and it is captured again.
    mutating func forget(_ pane: TmuxPaneID) {
        panes.removeValue(forKey: pane)
    }

    /// What was taken out since the last call, by pane.
    mutating func takeCuts() -> [TmuxPaneID: Cuts] {
        defer { cuts.removeAll() }
        return cuts
    }

    /// One line, newline included.
    private mutating func filterLine(_ line: UnsafeRawBufferPointer, into output: inout Data) {
        let bytes = Array(line.dropLast())
        guard let (pane, payloadStart) = TmuxKittyUploadScanner.header(bytes) else {
            output.append(contentsOf: line)
            return
        }
        var state = panes[pane] ?? Pane()
        // Most lines have no passthrough: those are passed on without unescaping.
        if state.state == .ground, Self.lacksPassthrough(bytes[payloadStart...]) {
            output.append(contentsOf: line)
            return
        }
        let payload = Self.unescaped(bytes[payloadStart...])
        var out: [UInt8] = []
        out.reserveCapacity(payload.count)
        var paneCuts = cuts[pane] ?? Cuts()
        for byte in payload { Self.read(byte, into: &state, out: &out, cuts: &paneCuts) }
        if state.held.count > Self.heldLimit {
            state.held.removeLast(state.held.count - Self.heldLimit)
        }
        if paneCuts != Cuts() || cuts[pane] != nil { cuts[pane] = paneCuts }
        panes[pane] = state.state == .ground && state.held.isEmpty ? nil : state
        if out == payload {
            output.append(contentsOf: line)
        } else {
            output.append(contentsOf: bytes[..<payloadStart])
            output.append(TmuxKittyUploadScanner.controlEscaped(Data(out)))
            output.append(Self.newline)
        }
    }

    private static let escapedStart = Array(#"\033Ptmux;"#.utf8)

    /// Whether an escaped payload has no passthrough start, whole or begun at its end.
    private static func lacksPassthrough(_ payload: ArraySlice<UInt8>) -> Bool {
        let escapedESC = Array(#"\033"#.utf8)
        var index = payload.startIndex
        while let found = payload[index...].firstIndex(of: backslash) {
            let rest = payload[found...]
            if rest.starts(with: escapedStart) { return false }
            // A start cut at the line's end: an ESC and part of `Ptmux;` (or nothing after it).
            if rest.count < escapedStart.count, escapedStart.starts(with: rest) { return false }
            index = found + (rest.starts(with: escapedESC) ? escapedESC.count : 1)
            if index >= payload.endIndex { break }
        }
        return true
    }

    /// An escaped payload's bytes: `\ooo` (three octal digits) is one byte.
    private static func unescaped(_ payload: ArraySlice<UInt8>) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(payload.count)
        var index = payload.startIndex
        while index < payload.endIndex {
            let byte = payload[index]
            if byte == backslash, payload.endIndex - index >= 4,
               let value = octal(payload[(index + 1)...(index + 3)]) {
                bytes.append(value)
                index += 4
            } else {
                bytes.append(byte)
                index += 1
            }
        }
        return bytes
    }

    private static func octal(_ digits: ArraySlice<UInt8>) -> UInt8? {
        var value = 0
        for digit in digits {
            guard digit >= UInt8(ascii: "0"), digit <= UInt8(ascii: "7") else { return nil }
            value = value * 8 + Int(digit - UInt8(ascii: "0"))
        }
        return value <= 0xFF ? UInt8(value) : nil
    }
}

/// Reading a pane's bytes, one state at a time.
extension TmuxPassthroughFilter {
    private static func read(_ byte: UInt8, into pane: inout Pane, out: inout [UInt8], cuts: inout Cuts) {
        switch pane.state {
        case .ground:
            out.append(byte)
            if byte == esc { pane.state = .prefix(0) }
        case .prefix(let matched):
            out.append(byte)
            pane.state = afterPrefix(matched, byte)
        case .inner:
            if byte == esc {
                pane.state = .innerEscape
            } else {
                out.append(byte)
            }
        case .innerEscape:
            readAfterInnerESC(byte, into: &pane, out: &out, cuts: &cuts)
        case .foreign(let kind):
            readForeign(byte, kind: kind, into: &pane, cuts: &cuts)
        case .foreignEscape(let kind):
            readForeignESC(byte, kind: kind, into: &pane, cuts: &cuts)
        case .afterForeign:
            readAfterForeign(byte, into: &pane, out: &out, cuts: &cuts)
        case .gapEscape:
            readAfterGapESC(byte, into: &pane, out: &out, cuts: &cuts)
        }
    }

    /// The state after `matched` bytes of `Ptmux;` and then `byte`.
    private static func afterPrefix(_ matched: Int, _ byte: UInt8) -> State {
        if byte == prefix[matched] {
            return matched + 1 == prefix.count ? .inner : .prefix(matched + 1)
        }
        return byte == esc ? .prefix(0) : .ground
    }

    /// The byte after an ESC inside an OSC or a string: `ESC \` ends it.
    private static func readForeignESC(_ byte: UInt8, kind: Kind, into pane: inout Pane, cuts: inout Cuts) {
        pane.sequence.append(byte)
        if byte == backslash {
            endSequence(&pane, cuts: &cuts)
        } else if byte != esc {
            pane.state = .foreign(kind)
        }
    }

    /// The byte after a passthrough's ESC: a doubled ESC, the passthrough's end, or another program's sequence.
    private static func readAfterInnerESC(_ byte: UInt8, into pane: inout Pane, out: inout [UInt8], cuts: inout Cuts) {
        switch byte {
        case esc:
            out.append(contentsOf: [esc, esc])
            pane.state = .inner
        case backslash:
            out.append(contentsOf: [esc, backslash])
            out.append(contentsOf: pane.held)
            pane.held.removeAll()
            pane.state = .ground
        default:
            startForeign(byte, into: &pane, out: &out, cuts: &cuts)
        }
    }

    /// Another program's sequence, begun with ESC and `byte`: read to its end by its kind.
    private static func startForeign(_ byte: UInt8, into pane: inout Pane, out: inout [UInt8], cuts: inout Cuts) {
        cuts.sequences += 1
        pane.sequence = [esc, byte]
        switch byte {
        case UInt8(ascii: "["): pane.state = .foreign(.csi)
        case UInt8(ascii: "]"): pane.state = .foreign(.osc)
        case UInt8(ascii: "P"), UInt8(ascii: "_"), UInt8(ascii: "^"), UInt8(ascii: "X"):
            pane.state = .foreign(.string)
        case 0x20...0x2F: pane.state = .foreign(.escape)
        case 0x30...0x7E: endSequence(&pane, cuts: &cuts)
        default:
            // An ESC before a control character: the ESC alone is the program's.
            pane.sequence = [esc]
            endSequence(&pane, cuts: &cuts)
            read(byte, into: &pane, out: &out, cuts: &cuts)
        }
    }

    private static func readForeign(_ byte: UInt8, kind: Kind, into pane: inout Pane, cuts: inout Cuts) {
        pane.sequence.append(byte)
        switch kind {
        case .csi:
            if (0x40...0x7E).contains(byte) { endSequence(&pane, cuts: &cuts) }
        case .escape:
            if !(0x20...0x2F).contains(byte) { endSequence(&pane, cuts: &cuts) }
        case .osc, .string:
            if byte == esc {
                pane.state = .foreignEscape(kind)
            } else if kind == .osc, byte == bel {
                endSequence(&pane, cuts: &cuts)
            }
        }
        if case .foreign = pane.state, pane.sequence.count >= sequenceLimit { endSequence(&pane, cuts: &cuts) }
    }

    private static func readAfterForeign(_ byte: UInt8, into pane: inout Pane, out: inout [UInt8], cuts: inout Cuts) {
        if byte == esc {
            pane.state = .gapEscape
        } else {
            pane.gap.append(byte)
            if pane.gap.count >= gapLimit {
                resolveGap(&pane, out: &out, cuts: &cuts)
                pane.state = .inner
            }
        }
    }

    /// The byte after an ESC that ended a gap: the upload's own ESC, or the program's next sequence.
    private static func readAfterGapESC(_ byte: UInt8, into pane: inout Pane, out: inout [UInt8], cuts: inout Cuts) {
        if byte == esc || byte == backslash {
            // The upload's own ESC: the text before it ends where a payload's bytes go on.
            resolveGap(&pane, out: &out, cuts: &cuts)
        } else if pane.gap.count < sameWriteGap {
            // The program's next sequence, close by: all between is the program's.
            pane.held.append(contentsOf: pane.gap)
            cuts.bytes += pane.gap.count
            pane.gap.removeAll()
        } else {
            resolveGap(&pane, out: &out, cuts: &cuts)
        }
        pane.state = .innerEscape
        read(byte, into: &pane, out: &out, cuts: &cuts)
    }

    private static func endSequence(_ pane: inout Pane, cuts: inout Cuts) {
        pane.held.append(contentsOf: pane.sequence)
        cuts.bytes += pane.sequence.count
        pane.sequence.removeAll()
        pane.state = .afterForeign
    }

    /// The bytes after a foreign sequence: the program's text first, through the last byte a kitty payload never
    /// has, then the payload again.
    private static func resolveGap(_ pane: inout Pane, out: inout [UInt8], cuts: inout Cuts) {
        if let last = pane.gap.lastIndex(where: { !isPayloadByte($0) }) {
            pane.held.append(contentsOf: pane.gap[...last])
            cuts.bytes += last + 1
            out.append(contentsOf: pane.gap[(last + 1)...])
        } else {
            out.append(contentsOf: pane.gap)
        }
        pane.gap.removeAll()
    }

    private static func isPayloadByte(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
             UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "+"), UInt8(ascii: "/"), UInt8(ascii: "="):
            return true
        default:
            return false
        }
    }
}
