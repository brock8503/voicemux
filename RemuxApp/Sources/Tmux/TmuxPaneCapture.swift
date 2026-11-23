import Foundation

/// The text of one pane's recent output.
struct TmuxPaneText: Equatable, Sendable {
    let paneID: TmuxPaneID
    let text: String
    /// Whether older output was omitted, by the line count or the byte cap.
    let truncated: Bool
}

/// The recent text of a pane on a server that names panes by string (Herdr).
struct PaneTextCapture: Equatable, Sendable {
    let text: String
    /// Whether older output was omitted, by the line count or the byte cap.
    let truncated: Bool
}

/// Builds and bounds a `capture-pane` request. The capture is plain text: no
/// `-e`, so no escape sequences reach the reader, and `-J` joins wrapped lines.
enum TmuxPaneCapture {
    static let lineRange = 1...500

    static func clampedLines(_ lines: Int) -> Int {
        min(max(lines, lineRange.lowerBound), lineRange.upperBound)
    }

    static func command(paneID: TmuxPaneID, lines: Int) -> String {
        let clamped = clampedLines(lines)
        return "capture-pane -p -J -t %\(paneID.rawValue) -S -\(clamped)"
    }

    /// Drops trailing blank lines (empty, or only spaces and tabs, which `-J`
    /// keeps), keeps the last `lines` lines (`capture-pane
    /// -S -N` returns N scrollback lines plus the whole visible screen), then
    /// keeps the last `maxBytes` UTF-8 bytes, starting on a line boundary (or,
    /// in a single over-long line, on a character boundary).
    static func trimmed(
        _ text: String,
        lines: Int = .max,
        maxBytes: Int = 4096
    ) -> (text: String, truncated: Bool) {
        var body = Substring(text)
        while true {
            while let last = body.last, last.isNewline { body.removeLast() }
            let lineStart = body.lastIndex(where: \.isNewline).map { body.index(after: $0) } ?? body.startIndex
            let lastLine = body[lineStart...]
            guard !lastLine.isEmpty, lastLine.allSatisfy({ $0 == " " || $0 == "\t" }) else { break }
            body = body[..<lineStart]
        }
        var rows = body.split(separator: "\n", omittingEmptySubsequences: false)
        let droppedRows = rows.count > lines
        if droppedRows {
            rows = Array(rows.suffix(max(lines, 0)))
            body = Substring(rows.joined(separator: "\n"))
        }
        let bytes = Array(body.utf8)
        guard bytes.count > maxBytes else { return (String(body), droppedRows) }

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
