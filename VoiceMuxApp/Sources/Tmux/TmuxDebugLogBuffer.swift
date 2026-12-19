import Foundation

/// The log lines the debug stream has yet to send, oldest first, capped by lines and bytes. Past a cap the oldest go,
/// and the next batch begins with one line saying how many went.
struct TmuxDebugLogBuffer {
    static let droppedPrefix = "debugStream.dropped count="

    let maxLines: Int
    let maxBytes: Int
    private var lines: [String] = []
    /// Where the oldest kept line is in `lines`; the ones before it are dropped and compacted away now and then.
    private var head = 0
    private var bytes = 0
    private var droppedCount = 0

    init(maxLines: Int = 2_000, maxBytes: Int = 1_000_000) {
        self.maxLines = maxLines
        self.maxBytes = maxBytes
    }

    var isEmpty: Bool {
        head == lines.count && droppedCount == 0
    }

    mutating func add(_ line: String) {
        lines.append(line)
        bytes += Self.size(of: line)
        dropOverCap()
    }

    /// Every held line, each ending in a newline, after the dropped-lines note when lines were dropped; nil when
    /// nothing is held. The buffer is empty afterwards.
    mutating func takeBatch() -> String? {
        guard !isEmpty else { return nil }
        var batch = droppedCount > 0 ? "\(Self.droppedPrefix)\(droppedCount)\n" : ""
        for line in lines[head...] {
            batch += line
            batch += "\n"
        }
        removeAll()
        return batch
    }

    /// Puts a batch that could not be sent back ahead of the lines added since, under the same caps.
    mutating func putBack(_ batch: String) {
        var returned = batch.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        if let first = returned.first, first.hasPrefix(Self.droppedPrefix) {
            droppedCount += Int(first.dropFirst(Self.droppedPrefix.count)) ?? 0
            returned.removeFirst()
        }
        lines = returned + lines[head...]
        head = 0
        bytes += returned.reduce(0) { $0 + Self.size(of: $1) }
        dropOverCap()
    }

    mutating func removeAll() {
        lines.removeAll()
        head = 0
        bytes = 0
        droppedCount = 0
    }

    private mutating func dropOverCap() {
        while lines.count - head > maxLines || (bytes > maxBytes && lines.count - head > 1) {
            bytes -= Self.size(of: lines[head])
            head += 1
            droppedCount += 1
        }
        if head > 0, head >= lines.count / 2 {
            lines.removeFirst(head)
            head = 0
        }
    }

    private static func size(of line: String) -> Int {
        line.utf8.count + 1
    }
}
