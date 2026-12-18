import Foundation

/// Where tmux's control-mode stream stands after the bytes fed so far: at the start of a line or not, and inside a
/// command's reply (`%begin` to `%end` or `%error`) or not. A line the app adds to the stream (a kept kitty upload's
/// `%output`) goes in only at a line's start outside a reply, where tmux could have written it.
///
/// A reply carries raw text: a capture of a pane that shows tmux's own protocol (`tmux -C` run in it) brings lines
/// shaped like notifications, and even like `%end`. As GhosttyKit's parser does, only a line shaped as tmux's guard
/// (`%end` or `%error` and three numbers) ends a reply.
struct TmuxControlLineFraming: Equatable, Sendable {
    private enum LineKind: Equatable, Sendable {
        case undecided
        case notification
        case reply
    }

    private(set) var isAtLineStart = true
    private(set) var isInReply = false
    private var kind = LineKind.undecided
    /// The current line's first bytes, enough to read a guard line whole.
    private var head: [UInt8] = []
    private var isLongLine = false
    /// How many of `head`'s bytes an earlier chunk held back, before the line was known to be a notification.
    private var heldCount = 0
    /// When the open reply's `%begin` ended, in nanoseconds of uptime.
    private var replyStartedAt: UInt64 = 0

    private static let begin = Array("%begin ".utf8)
    private static let end = Array("%end".utf8)
    private static let error = Array("%error".utf8)
    private static let headLength = 80
    private static let newline = UInt8(ascii: "\n")
    private static let digits = UInt8(ascii: "0")...UInt8(ascii: "9")

    /// Whether a whole line can be added now.
    var acceptsLine: Bool { isAtLineStart && !isInReply }

    mutating func scan(_ data: Data) {
        _ = notifications(in: data)
    }

    /// Follows `data` and returns it without its replies' lines, `%begin` and the guard included: what the scanners
    /// of notifications should read. A line's first bytes that could still start a `%begin` are held back until the
    /// line shows what it is.
    /// How long one reply may stay open before the framing leaves it, in nanoseconds: far longer than any reply
    /// takes, even a long history's capture on a slow link. A guard line that never comes, or never reads as one,
    /// would otherwise hide every notification after it for the rest of the session.
    static let replyLimit: UInt64 = 60_000_000_000

    mutating func notifications(in data: Data, now: UInt64 = DispatchTime.now().uptimeNanoseconds) -> Data {
        guard !data.isEmpty else { return data }
        leaveStuckReply(now: now)
        var released: [UInt8] = []
        var ranges: [Range<Int>] = []
        data.withUnsafeBytes { bytes in
            var start = 0
            while start < bytes.count {
                let rest = UnsafeRawBufferPointer(rebasing: bytes[start...])
                let found = rest.firstIndex(of: Self.newline).map { start + $0 }
                let pieceEnd = found ?? bytes.count
                note(UnsafeRawBufferPointer(rebasing: bytes[start..<pieceEnd]))
                if kind == .undecided { decide(isEnded: found != nil, releasing: &released) }
                if kind == .notification {
                    Self.keep(start..<(found.map { $0 + 1 } ?? pieceEnd), in: &ranges)
                }
                if pieceEnd > start { isAtLineStart = false }
                guard found != nil else {
                    if kind == .undecided { heldCount = head.count }
                    break
                }
                endLine(now: now)
                start = pieceEnd + 1
            }
        }
        if released.isEmpty, ranges.count == 1, ranges[0] == 0..<data.count { return data }
        var kept = Data(released)
        data.withUnsafeBytes { bytes in
            for range in ranges { kept.append(contentsOf: UnsafeRawBufferPointer(rebasing: bytes[range])) }
        }
        return kept
    }

    private static func keep(_ range: Range<Int>, in ranges: inout [Range<Int>]) {
        if let last = ranges.last, last.upperBound == range.lowerBound {
            ranges[ranges.count - 1] = last.lowerBound..<range.upperBound
        } else {
            ranges.append(range)
        }
    }

    private mutating func note(_ piece: UnsafeRawBufferPointer) {
        let room = Self.headLength - head.count
        if piece.count > room { isLongLine = true }
        if room > 0 { head.append(contentsOf: piece.prefix(room)) }
    }

    private mutating func decide(isEnded: Bool, releasing released: inout [UInt8]) {
        if isInReply || head.starts(with: Self.begin) {
            kind = .reply
        } else if isEnded || head.count >= Self.begin.count || !Self.begin.starts(with: head) {
            kind = .notification
            released += head.prefix(heldCount)
        }
    }

    /// Leaves a reply open past `replyLimit`; the rest of the line it is on stays out.
    private mutating func leaveStuckReply(now: UInt64) {
        guard isInReply, now > replyStartedAt, now - replyStartedAt > Self.replyLimit else { return }
        VoiceMuxLog.warning(.tmux, "framing.replyStuck", ["seconds": (now - replyStartedAt) / 1_000_000_000])
        isInReply = false
    }

    private mutating func endLine(now: UInt64) {
        if !isInReply, head.starts(with: Self.begin) {
            isInReply = true
            replyStartedAt = now
        } else if isInReply, !isLongLine, Self.isGuardEnd(head) {
            isInReply = false
        }
        head.removeAll(keepingCapacity: true)
        isLongLine = false
        heldCount = 0
        kind = .undecided
        isAtLineStart = true
    }

    /// `%end` or `%error` and three numbers, as tmux writes a reply's guard.
    private static func isGuardEnd(_ line: [UInt8]) -> Bool {
        var line = line[...]
        if line.last == UInt8(ascii: "\r") { line = line.dropLast() }
        let fields = line.split(separator: UInt8(ascii: " "), omittingEmptySubsequences: false)
        guard fields.count == 4, fields[0].elementsEqual(end) || fields[0].elementsEqual(error) else { return false }
        return fields.dropFirst().allSatisfy { field in
            !field.isEmpty && field.count <= 20 && field.allSatisfy { digits.contains($0) }
        }
    }
}
