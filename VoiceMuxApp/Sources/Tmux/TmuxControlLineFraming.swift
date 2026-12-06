import Foundation

/// Where tmux's control-mode stream stands after the bytes fed so far: at the start of a line or not, and inside a
/// command's reply (`%begin` to `%end` or `%error`) or not. A line the app adds to the stream (a kept kitty upload's
/// `%output`) goes in only at a line's start outside a reply, where tmux could have written it.
struct TmuxControlLineFraming: Equatable, Sendable {
    private(set) var isAtLineStart = true
    private(set) var isInReply = false
    /// The current line's first bytes, enough to tell `%begin `, `%end ` and `%error ` apart.
    private var head: [UInt8] = []

    private static let begin = Array("%begin ".utf8)
    private static let end = Array("%end ".utf8)
    private static let error = Array("%error ".utf8)
    private static let headLength = 7
    private static let newline = UInt8(ascii: "\n")

    /// Whether a whole line can be added now.
    var acceptsLine: Bool { isAtLineStart && !isInReply }

    mutating func scan(_ data: Data) {
        data.withUnsafeBytes { scan($0) }
    }

    mutating func scan(_ bytes: UnsafeRawBufferPointer) {
        for byte in bytes {
            if byte == Self.newline {
                endLine()
            } else {
                if head.count < Self.headLength { head.append(byte) }
                isAtLineStart = false
            }
        }
    }

    private mutating func endLine() {
        if head.starts(with: Self.begin) {
            isInReply = true
        } else if head.starts(with: Self.end) || head.starts(with: Self.error) {
            isInReply = false
        }
        head.removeAll(keepingCapacity: true)
        isAtLineStart = true
    }
}
