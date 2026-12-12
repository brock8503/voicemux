import Foundation

/// Finds the kitty image uploads in tmux's control-mode output, before it is fed, so the app can keep a copy of each
/// (`KittyImageDiskCache`): tmux keeps none of a passthrough, and a relaunched app can only get a picture back from
/// its own copy.
///
/// A program in tmux (kitty-img) sends each kitty command wrapped for passthrough, `ESC P tmux ; <command with every
/// ESC doubled> ESC \`, and tmux writes it on the pane's `%output %<pane> ` or `%extended-output %<pane> <age> : `
/// line, octal-escaped: control characters and backslashes as `\NNN`. A command, an upload's chunk or the whole
/// passthrough can be split across lines, and the transport's chunks split lines anywhere.
///
/// An upload is kept only when replaying it can't draw anything by itself or depend on files: an image id (`i`),
/// sent directly (`t=d`), and only transmitted (`a=t`) or put as a virtual placement for Unicode placeholders
/// (`a=T,U=1`). Its chunks (`m=1` until the last) are kept as they came, one passthrough each. A delete that frees a
/// picture, by id (`a=d,d=I`) or all of them (`d=A`), is passed on too, so a deleted picture isn't brought back.
///
/// Only names and sizes leave the scanner's events through the log; the bytes go to the cache alone. Used on the
/// controller's queue.
struct TmuxKittyUploadScanner {
    /// What a chunk of output did to a pane's kitty images.
    enum Event: Equatable, Sendable {
        /// A whole upload of `imageID`: its passthroughs, each `ESC P tmux ; ... ESC \` with ESC doubled inside, as
        /// the program sent them.
        case upload(TmuxPaneID, imageID: UInt32, passthroughs: [Data])
        /// The program deleted `imageID`.
        case deleted(TmuxPaneID, imageID: UInt32)
        /// The program deleted all its images.
        case deletedAll(TmuxPaneID)
    }

    /// The longest line kept while it is unfinished; a longer one is dropped, and with it any upload it was part of.
    static let lineLimit = 16 << 20
    /// The largest upload kept, in passthrough bytes; a larger one is dropped.
    static let uploadLimit = 32 << 20

    private static let headers: [[UInt8]] = ["%output %", "%extended-output %"].map { Array($0.utf8) }
    /// The passthrough's start, as tmux escapes it.
    private static let escapedStart = Array(#"\033Ptmux;"#.utf8)
    private static let start: [UInt8] = [0x1B] + Array("Ptmux;".utf8)
    private static let esc: UInt8 = 0x1B
    private static let backslash = UInt8(ascii: "\\")
    private static let newline = UInt8(ascii: "\n")

    /// A pane's place in its output.
    private struct PaneState {
        /// The passthrough being read, ESC undoubled, from just after its start; nil outside one.
        var passthrough: [UInt8]?
        /// The last byte read in the passthrough was an ESC whose partner hasn't come yet.
        var pendingEscape = false
        /// Escaped bytes from the end of the last line, outside a passthrough, that may begin one's start.
        var carry: [UInt8] = []
        /// An octal escape the last line ended inside, as far as it got (the backslash and up to two digits).
        var partialEscape: [UInt8] = []
        /// The upload whose chunks are still coming.
        var upload: Upload?
    }

    private struct Upload {
        let imageID: UInt32
        /// Whether the upload is one to keep; one that isn't is still followed to its last chunk.
        let keeps: Bool
        var passthroughs: [Data]
        var bytes: Int
    }

    private var panes: [TmuxPaneID: PaneState] = [:]
    /// The unfinished line the last chunk ended in.
    private var line: [UInt8] = []
    private var lineOverflowed = false

    /// The uploads and deletes `chunk` finished, in their order.
    mutating func scan(_ chunk: Data) -> [Event] {
        chunk.withUnsafeBytes { scan($0) }
    }

    mutating func scan(_ chunk: UnsafeRawBufferPointer) -> [Event] {
        guard let base = chunk.baseAddress, !chunk.isEmpty else { return [] }
        var events: [Event] = []
        var start = 0
        while start < chunk.count {
            let found = memchr(base + start, Int32(Self.newline), chunk.count - start)
            let end = found.map { base.distance(to: UnsafeRawPointer($0)) } ?? chunk.count
            append(UnsafeRawBufferPointer(rebasing: chunk[start..<end]))
            guard found != nil else { break }
            if !lineOverflowed { scanLine(&events) }
            line.removeAll(keepingCapacity: line.count < 1 << 16)
            lineOverflowed = false
            start = end + 1
        }
        return events
    }

    /// Whether `pane`'s output stopped inside a passthrough, or between an upload's chunks, or just after an ESC that
    /// may start a passthrough: anything fed for the pane there would land inside it, and an upload put in between
    /// the chunks of another loses both.
    func isMidUpload(_ pane: TmuxPaneID) -> Bool {
        guard let state = panes[pane] else { return false }
        if state.passthrough != nil || state.upload != nil || !state.partialEscape.isEmpty { return true }
        // The carry is the line's escaped end: a passthrough's start begun there, from its ESC (`\033`) on.
        return (4..<Self.escapedStart.count).contains { length in
            state.carry.count >= length && state.carry.suffix(length).elementsEqual(Self.escapedStart.prefix(length))
        }
    }

    /// Drops what is known of `pane`'s output, as when it closes.
    mutating func forget(_ pane: TmuxPaneID) {
        panes[pane] = nil
    }

    private mutating func append(_ bytes: UnsafeRawBufferPointer) {
        guard !lineOverflowed else { return }
        guard line.count + bytes.count <= Self.lineLimit else {
            // A line this long is no upload worth keeping; its pane starts again after it.
            lineOverflowed = true
            if let pane = Self.header(line)?.pane { panes[pane] = nil }
            line.removeAll()
            return
        }
        line.append(contentsOf: bytes)
    }

    private mutating func scanLine(_ events: inout [Event]) {
        if let paused = TmuxPauseScanner.pausedPane(line) {
            // tmux drops the pane's output from here until the client recaptures it: an upload under way lost its
            // middle, and its first chunk and a later one aren't a picture to keep. Read in order with the output,
            // so a pause in the same chunk as an upload's chunks cuts the right one.
            panes[paused] = nil
            return
        }
        guard let (pane, payloadStart) = Self.header(line) else { return }
        var payloadEnd = line.count
        if payloadEnd > payloadStart, line[payloadEnd - 1] == UInt8(ascii: "\r") { payloadEnd -= 1 }
        // Taken out while it changes, so its buffers aren't copied.
        var state = panes.removeValue(forKey: pane) ?? PaneState()
        var index = payloadStart
        if state.passthrough == nil, state.partialEscape.isEmpty {
            guard let start = firstPassthrough(in: payloadStart..<payloadEnd, state: &state) else {
                if state.upload != nil || !state.carry.isEmpty { panes[pane] = state }
                return
            }
            index = start
        }
        while index < payloadEnd {
            let escaped = line[index]
            index += 1
            guard let byte = Self.unescaped(escaped, partial: &state.partialEscape) else { continue }
            read(byte, into: &state, pane: pane, events: &events)
            if state.passthrough == nil, index < payloadEnd {
                // Back outside a passthrough: find the next start the fast way.
                guard let start = nextPassthrough(in: index..<payloadEnd, state: &state) else { break }
                index = start
            }
        }
        panes[pane] = state
    }

    /// Where the first passthrough in `payload` begins, after its start, which may have begun in the last line's
    /// carry; nil with none, the carry then holding the payload's end. Most output holds no passthrough: its start
    /// is looked for, escaped, before a byte is read.
    private func firstPassthrough(in payload: Range<Int>, state: inout PaneState) -> Int? {
        let searched = state.carry + line[payload]
        guard let found = Self.firstIndex(of: Self.escapedStart, in: searched) else {
            state.carry = Array(searched.suffix(Self.escapedStart.count - 1))
            return nil
        }
        // A start that began in the carry is whole once this line's part is read.
        let fromLine = found - state.carry.count
        state.passthrough = []
        state.carry = []
        return payload.lowerBound + fromLine + Self.escapedStart.count
    }

    /// Where the next passthrough in `rest` begins, after its start; nil with none, the carry then holding its end.
    private func nextPassthrough(in rest: Range<Int>, state: inout PaneState) -> Int? {
        guard let found = Self.firstIndex(of: Self.escapedStart, in: Array(line[rest])) else {
            state.carry = Array(line[rest].suffix(Self.escapedStart.count - 1))
            return nil
        }
        state.passthrough = []
        return rest.lowerBound + found + Self.escapedStart.count
    }

    /// One byte of a passthrough, unescaped.
    private mutating func read(_ byte: UInt8, into state: inout PaneState, pane: TmuxPaneID, events: inout [Event]) {
        guard state.passthrough != nil else { return }
        if state.pendingEscape {
            state.pendingEscape = false
            if byte == Self.backslash {
                let command = state.passthrough ?? []
                state.passthrough = nil
                finish(command, state: &state, pane: pane, events: &events)
                return
            }
            // A doubled ESC is one; tmux drops a lone ESC inside a passthrough, and so does this.
            state.passthrough!.append(byte)
        } else if byte == Self.esc {
            state.pendingEscape = true
        } else {
            state.passthrough!.append(byte)
        }
        if state.passthrough!.count > Self.uploadLimit {
            state.passthrough = nil
            state.pendingEscape = false
            state.upload = nil
        }
    }

    /// A whole passthrough's command, ESC undoubled: a kitty graphics command is `ESC _ G <keys> ; <data> ESC \`.
    private func finish(_ command: [UInt8], state: inout PaneState, pane: TmuxPaneID, events: inout [Event]) {
        let prefix: [UInt8] = [Self.esc, UInt8(ascii: "_"), UInt8(ascii: "G")]
        guard command.count >= prefix.count + 2, command.starts(with: prefix),
              command[command.count - 2] == Self.esc, command[command.count - 1] == Self.backslash
        else { return }
        let body = command[prefix.count..<(command.count - 2)]
        let keysEnd = body.firstIndex(of: UInt8(ascii: ";")) ?? body.endIndex
        let keys = Self.keys(body[body.startIndex..<keysEnd])
        let passthrough = Data(Self.start + Self.doublingEscapes(command) + [Self.esc, Self.backslash])

        if let upload = state.upload, keys["a"] == nil, keys["i"] == nil, keys["I"] == nil {
            // The next chunk of the upload under way: only `m` (and `q`) come with it.
            let more = keys["m"] == "1"
            state.upload = Self.continued(upload, with: passthrough, more: more, pane: pane, events: &events)
            return
        }
        state.upload = nil
        let imageID = keys["i"].flatMap { UInt32($0) } ?? 0
        switch keys["a"] ?? "t" {
        case "t", "T":
            state.upload = Self.started(
                keys: keys, imageID: imageID, passthrough: passthrough, pane: pane, events: &events
            )
        case "d":
            // Only the upper case deletes free the picture; the lower case ones take its placements away and keep
            // it for the program to place again, so the kept copy stays too.
            switch keys["d"] ?? "a" {
            case "A": events.append(.deletedAll(pane))
            case "I" where imageID > 0: events.append(.deleted(pane, imageID: imageID))
            default: break
            }
        default:
            break
        }
    }

    /// The pane a `%output` or `%extended-output` line is for, and where its payload starts.
    static func header(_ line: [UInt8]) -> (pane: TmuxPaneID, payloadStart: Int)? {
        guard let prefix = headers.first(where: { line.starts(with: $0) }) else { return nil }
        var index = prefix.count
        var value: UInt64 = 0
        while index < line.count, line[index] >= UInt8(ascii: "0"), line[index] <= UInt8(ascii: "9") {
            let (times, overflowTimes) = value.multipliedReportingOverflow(by: 10)
            let (sum, overflowSum) = times.addingReportingOverflow(UInt64(line[index] - UInt8(ascii: "0")))
            guard !overflowTimes, !overflowSum else { return nil }
            value = sum
            index += 1
        }
        guard index > prefix.count, index < line.count, line[index] == UInt8(ascii: " ") else { return nil }
        index += 1
        if prefix == headers[1] {
            // `%extended-output %<pane> <age> : <payload>`
            guard let colon = line[index...].firstIndex(of: UInt8(ascii: ":")), colon + 1 < line.count,
                  line[colon + 1] == UInt8(ascii: " ")
            else { return nil }
            index = colon + 2
        }
        return (TmuxPaneID(rawValue: value), index)
    }

    /// A kitty command's `key=value` pairs.
    private static func keys(_ text: ArraySlice<UInt8>) -> [String: String] {
        var keys: [String: String] = [:]
        for pair in text.split(separator: UInt8(ascii: ",")) {
            guard let equals = pair.firstIndex(of: UInt8(ascii: "=")) else { continue }
            let key = String(decoding: pair[pair.startIndex..<equals], as: UTF8.self)
            keys[key] = String(decoding: pair[(equals + 1)...], as: UTF8.self)
        }
        return keys
    }

    private static func doublingEscapes(_ bytes: [UInt8]) -> [UInt8] {
        var doubled: [UInt8] = []
        doubled.reserveCapacity(bytes.count + 8)
        for byte in bytes {
            doubled.append(byte)
            if byte == esc { doubled.append(esc) }
        }
        return doubled
    }

    private static func firstIndex(of pattern: [UInt8], in bytes: [UInt8]) -> Int? {
        guard bytes.count >= pattern.count else { return nil }
        return bytes.withUnsafeBytes { haystack in
            pattern.withUnsafeBytes { needle in
                memmem(haystack.baseAddress, haystack.count, needle.baseAddress, needle.count).map {
                    haystack.baseAddress!.distance(to: UnsafeRawPointer($0))
                }
            }
        }
    }

    /// `bytes` as tmux writes them in `%output`: control characters and backslashes as three-digit octal, every other
    /// byte as it is.
    static func controlEscaped(_ bytes: Data) -> Data {
        var escaped = Data()
        escaped.reserveCapacity(bytes.count + bytes.count / 8)
        for byte in bytes {
            if byte < 0x20 || byte == backslash {
                escaped.append(backslash)
                escaped.append(UInt8(ascii: "0") + (byte >> 6))
                escaped.append(UInt8(ascii: "0") + ((byte >> 3) & 7))
                escaped.append(UInt8(ascii: "0") + (byte & 7))
            } else {
                escaped.append(byte)
            }
        }
        return escaped
    }
}

// The steps of reading a line and finishing a command that need no scanner state.
extension TmuxKittyUploadScanner {
    /// The byte tmux's `%output` escaping stands for, from `escaped` and the octal escape it may be part of:
    /// nil while an escape is unfinished, or when one isn't octal and is skipped.
    private static func unescaped(_ escaped: UInt8, partial: inout [UInt8]) -> UInt8? {
        guard !partial.isEmpty || escaped == backslash else { return escaped }
        partial.append(escaped)
        guard partial.count == 4 else { return nil }
        let digits = partial.dropFirst().map { Int($0) - Int(UInt8(ascii: "0")) }
        partial = []
        guard digits.allSatisfy({ (0...7).contains($0) }) else { return nil }
        return UInt8(truncatingIfNeeded: digits[0] * 64 + digits[1] * 8 + digits[2])
    }

    /// `upload` with its next chunk, `passthrough`: still coming while there is `more`, else passed on if kept; nil
    /// once it ends or passes the limit.
    private static func continued(
        _ upload: Upload, with passthrough: Data, more: Bool, pane: TmuxPaneID, events: inout [Event]
    ) -> Upload? {
        var upload = upload
        upload.passthroughs.append(passthrough)
        upload.bytes += passthrough.count
        guard upload.bytes <= uploadLimit else { return nil }
        if more { return upload }
        if upload.keeps { events.append(.upload(pane, imageID: upload.imageID, passthroughs: upload.passthroughs)) }
        return nil
    }

    /// The upload a transmit (`a=t` or `a=T`) begins: kept when replaying it can't draw or read files. Passed on at
    /// once when whole; returned while its chunks are still coming.
    private static func started(
        keys: [String: String], imageID: UInt32, passthrough: Data, pane: TmuxPaneID, events: inout [Event]
    ) -> Upload? {
        let action = keys["a"] ?? "t"
        let keeps = imageID > 0 && keys["I"] == nil && (keys["t"] ?? "d") == "d"
            && (action == "t" || keys["U"] == "1")
        let upload = Upload(imageID: imageID, keeps: keeps, passthroughs: [passthrough], bytes: passthrough.count)
        if keys["m"] == "1" { return upload }
        if keeps { events.append(.upload(pane, imageID: imageID, passthroughs: upload.passthroughs)) }
        return nil
    }
}
