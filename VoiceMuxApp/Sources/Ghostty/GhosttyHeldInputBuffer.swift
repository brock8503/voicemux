import Foundation

/// Text typed into the terminal while its session reconnects, held to be offered in the composer once it is back.
/// Nothing in it is ever sent on its own. It keeps what is printable: a Return runs nothing and is dropped, a
/// backspace edits what is held, and other control keys and escape sequences (arrows, Ctrl-C) are dropped.
struct GhosttyHeldInputBuffer: Equatable, Sendable {
    private enum EscapeState: Equatable, Sendable {
        case none
        /// After ESC, waiting for the byte that says what kind of sequence it starts.
        case escape
        /// Inside a CSI (`ESC [`) or SS3 (`ESC O`) sequence, until its final byte.
        case sequence
    }

    private(set) var text = ""
    private var escapeState = EscapeState.none
    /// The bytes of a character split across two writes.
    private var pendingBytes = Data()

    var isEmpty: Bool { text.isEmpty }

    mutating func append(_ bytes: Data) {
        var data = pendingBytes
        data.append(bytes)
        pendingBytes = Data()
        let decodable = Self.completeUTF8Prefix(of: data)
        pendingBytes = data.suffix(from: data.startIndex + decodable)
        for scalar in String(decoding: data.prefix(decodable), as: UTF8.self).unicodeScalars {
            receive(scalar)
        }
    }

    /// Returns what is held and empties the buffer.
    mutating func take() -> String {
        let held = text
        self = Self()
        return held
    }

    private mutating func receive(_ scalar: Unicode.Scalar) {
        switch escapeState {
        case .escape:
            if scalar.value == 0x1B { return }
            escapeState = (scalar == "[" || scalar == "O") ? .sequence : .none
            return
        case .sequence:
            if (0x40...0x7E).contains(scalar.value) { escapeState = .none }
            return
        case .none:
            break
        }
        switch scalar.value {
        case 0x1B:
            escapeState = .escape
        case 0x7F, 0x08:
            if !text.isEmpty { text.removeLast() }
        case 0x00..<0x20, 0x80..<0xA0:
            break
        default:
            text.unicodeScalars.append(scalar)
        }
    }

    /// How many leading bytes end on a whole UTF-8 character; a character cut off at the end waits for the rest.
    private static func completeUTF8Prefix(of data: Data) -> Int {
        let bytes = [UInt8](data)
        var index = bytes.count
        var continuation = 0
        while index > 0, continuation < 3, bytes[index - 1] & 0xC0 == 0x80 {
            index -= 1
            continuation += 1
        }
        guard index > 0 else { return bytes.count }
        let lead = bytes[index - 1]
        let length = lead & 0xE0 == 0xC0 ? 2 : lead & 0xF0 == 0xE0 ? 3 : lead & 0xF8 == 0xF0 ? 4 : 1
        return continuation + 1 < length ? index - 1 : bytes.count
    }
}
