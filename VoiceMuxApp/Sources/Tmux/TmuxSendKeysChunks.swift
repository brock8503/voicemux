import Foundation

/// Input split for tmux's send-keys. GhosttyKit sends each input as one `send-keys -H` with a key per byte, and tmux
/// 3.8's command parser fails one of about 10,000 keys ("parse error: yacc stack overflow"; 8,000 passed, 10,000
/// failed) and drops all of it. So long input, such as text the agent types, goes in several send-keys, in order.
enum TmuxSendKeysChunks {
    /// The most bytes one send-keys carries: well under the parser's limit, and above any key or short text.
    static let maxBytes = 2_048

    /// How far back from a piece's end an escape sequence's ESC moves the end before it.
    static let escapeLookBack = 16

    /// `bytes` in pieces of at most `maxBytes`, in order. A piece ends before a UTF-8 character's continuation
    /// byte where it can, so no character is split between two send-keys; and before an ESC in its last
    /// `escapeLookBack` bytes, as each send-keys is its own write to the pane and a sequence cut there (a bracketed
    /// paste's ESC[201~) would reach the program as a lone Escape, which Claude Code takes as an interrupt.
    static func split(_ bytes: Data, maxBytes: Int = maxBytes) -> [Data] {
        guard bytes.count > maxBytes else { return [bytes] }
        var chunks: [Data] = []
        var start = bytes.startIndex
        while start < bytes.endIndex {
            var end = min(start + maxBytes, bytes.endIndex)
            if end < bytes.endIndex {
                var boundary = end
                while boundary > start, bytes[boundary] & 0xC0 == 0x80 { boundary -= 1 }
                if boundary > start { end = boundary }
                let tail = max(start, end - escapeLookBack) ..< end
                if let escape = bytes[tail].lastIndex(of: 0x1B), escape > start { end = escape }
            }
            chunks.append(bytes.subdata(in: start ..< end))
            start = end
        }
        return chunks
    }

    /// One tracked input's completion over all its send-keys: called once, after the last answer, with whether
    /// tmux ran every one.
    final class Completion: @unchecked Sendable {
        private let lock = NSLock()
        private var remaining: Int
        private var succeeded = true
        private let completion: @Sendable (Bool) -> Void

        init(count: Int, completion: @escaping @Sendable (Bool) -> Void) {
            remaining = count
            self.completion = completion
        }

        /// One send-keys answered.
        @Sendable func finish(_ result: Bool) {
            let done: Bool? = lock.withLock {
                guard remaining > 0 else { return nil }
                remaining -= 1
                succeeded = succeeded && result
                return remaining == 0 ? succeeded : nil
            }
            if let done { completion(done) }
        }

        /// `count` send-keys that were never sent, because one before them wasn't admitted.
        func skip(_ count: Int) {
            for _ in 0 ..< count { finish(false) }
        }
    }
}
