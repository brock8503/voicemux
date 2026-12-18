import Foundation

/// Finds tmux renaming the session this client is attached to, or moving the client to another one, in its control-mode
/// output before it is fed. tmux sends `%session-renamed $N name` to every control client for any session's rename, by
/// anyone, and GhosttyKit's client leaves it alone; `%session-changed $N name` says which session is this client's, at
/// the attach and after a switch. The app never switches its client, so a later `%session-changed` to another session
/// is tmux's: a `switch-client` aimed at it, or, under `detach-on-destroy off`, the move of a client whose session was
/// killed (the controller tells them apart). tmux writes both names as they are, so a name runs to the line's end,
/// spaces and all.
///
/// The transport's chunks split lines anywhere: the scanner keeps the start of the line a chunk left unfinished, at
/// most `lineLimit` bytes, and reads a line only once it ends. A longer line is passed over whole, so a name is never
/// cut. Used on the controller's queue.
struct TmuxSessionRenameScanner {
    /// How much of a line is kept: far more than a session name anyone types.
    static let lineLimit = 512
    private static let changed = Array("%session-changed $".utf8)
    private static let renamed = Array("%session-renamed $".utf8)
    private static let newline = UInt8(ascii: "\n")

    /// The start of the line the last chunk left unfinished.
    private var line: [UInt8] = []
    /// The unfinished line ran past `lineLimit`.
    private var isLineTooLong = false
    /// The session this client is attached to, the number in its `$N`.
    private var attachedSessionID: [UInt8]?
    /// The name the last scan gave is the session tmux moved this client to, not a rename.
    private(set) var didSwitch = false

    /// The attached session's new name, or the name of the session tmux moved this client to, the last one if
    /// `chunk` ended more than one. `didSwitch` says which.
    mutating func scan(_ chunk: Data) -> String? {
        chunk.withUnsafeBytes { scan($0) }
    }

    mutating func scan(_ chunk: UnsafeRawBufferPointer) -> String? {
        guard let base = chunk.baseAddress, !chunk.isEmpty else { return nil }
        var name: String?
        didSwitch = false
        var start = 0
        while start < chunk.count {
            let found = memchr(base + start, Int32(Self.newline), chunk.count - start)
            let end = found.map { base.distance(to: UnsafeRawPointer($0)) } ?? chunk.count
            let room = Self.lineLimit - line.count
            if end - start > room { isLineTooLong = true }
            if room > 0 { line.append(contentsOf: chunk[start..<min(end, start + room)]) }
            guard found != nil else { break }
            if !isLineTooLong, let (followed, isSwitch) = read(line) { (name, didSwitch) = (followed, isSwitch) }
            line.removeAll(keepingCapacity: true)
            isLineTooLong = false
            start = end + 1
        }
        return name
    }

    /// Reads one whole line, its line end taken off: notes the attached session, and gives its new name or the
    /// session tmux switched the client to, with whether it was a switch.
    private mutating func read(_ whole: [UInt8]) -> (String, Bool)? {
        var line = whole[...]
        if line.last == UInt8(ascii: "\r") { line = line.dropLast() }
        let isChange = line.starts(with: Self.changed)
        guard isChange || line.starts(with: Self.renamed) else { return nil }
        let rest = line.dropFirst(Self.changed.count)
        guard let space = rest.firstIndex(of: UInt8(ascii: " ")), space > rest.startIndex else { return nil }
        let id = Array(rest[..<space])
        let name = rest[rest.index(after: space)...]
        if isChange {
            let attached = attachedSessionID
            attachedSessionID = id
            guard let attached, attached != id, !name.isEmpty else { return nil }
            return String(bytes: name, encoding: .utf8).map { ($0, true) }
        }
        guard id == attachedSessionID, !name.isEmpty else { return nil }
        return String(bytes: name, encoding: .utf8).map { ($0, false) }
    }
}
