import Foundation

/// The text of one pane's recent output.
struct TmuxPaneText: Equatable, Sendable {
    let paneID: TmuxPaneID
    let text: String
    /// Whether older output was dropped to fit the byte cap.
    let truncated: Bool
}

/// Builds and bounds a `capture-pane` request. The capture is plain text: no
/// `-e`, so no escape sequences reach the reader, and `-J` joins wrapped lines.
enum TmuxPaneCapture {
    static let lineRange = 1...500

    static func command(paneID: TmuxPaneID, lines: Int) -> String {
        let clamped = min(max(lines, lineRange.lowerBound), lineRange.upperBound)
        return "capture-pane -p -J -t %\(paneID.rawValue) -S -\(clamped)"
    }

    /// Drops trailing blank lines, then keeps the last `maxBytes` UTF-8 bytes,
    /// starting on a line boundary (or, in a single over-long line, on a
    /// character boundary).
    static func trimmed(_ text: String, maxBytes: Int = 4096) -> (text: String, truncated: Bool) {
        var body = Substring(text)
        while let last = body.last, last.isNewline { body.removeLast() }
        let bytes = Array(body.utf8)
        guard bytes.count > maxBytes else { return (String(body), false) }

        var start = bytes.count - maxBytes
        if bytes[start - 1] != UInt8(ascii: "\n") {
            if let newline = bytes[start...].firstIndex(of: UInt8(ascii: "\n")) {
                start = newline + 1
            } else {
                while start < bytes.count, bytes[start] & 0xC0 == 0x80 { start += 1 }
            }
        }
        return (String(decoding: bytes[start...], as: UTF8.self), true)
    }
}
