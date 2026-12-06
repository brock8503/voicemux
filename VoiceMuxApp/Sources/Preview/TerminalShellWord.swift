import Foundation

/// A path a shell would read through its quoting, as a command line prints it: `with\ space/a\ report.txt`,
/// `'~/x/a report.txt'`, `"~/x/Bob's notes.txt"`, or the concatenation the attachment insertion writes,
/// `~/'.cache/Bob'"'"'s report.txt'`. A tap anywhere on one opens the path it names, its spaces and all.
enum TerminalShellWord {
    typealias Cell = TerminalPreviewTapTarget.Cell

    /// A word of a line, as a shell splits it.
    struct Word: Equatable {
        /// Its characters' offsets in the line, half open.
        let range: Range<Int>
        /// What the shell reads: quotes gone, escapes undone.
        let value: String
        /// Whether it has any quoting or escaping, so that it reads other than it prints.
        let isQuoted: Bool
    }

    /// The words of `line` from `start` on, up to a quote that never closes, if one doesn't; `unterminatedFrom` is
    /// where that word began.
    static func words(in line: [Character], from start: Int = 0) -> (words: [Word], unterminatedFrom: Int?) {
        var words: [Word] = []
        var index = start
        let count = line.count
        while index < count {
            while index < count, line[index].isWhitespace { index += 1 }
            guard index < count else { break }
            let wordStart = index
            var value = ""
            var isQuoted = false
            while index < count, !line[index].isWhitespace {
                let character = line[index]
                switch character {
                case "\\":
                    isQuoted = true
                    if index + 1 < count { value.append(line[index + 1]) }
                    index += 2
                case "'":
                    isQuoted = true
                    guard let close = line[(index + 1)...].firstIndex(of: "'") else {
                        return (words, wordStart)
                    }
                    value += String(line[(index + 1)..<close])
                    index = close + 1
                case "\"":
                    isQuoted = true
                    var scan = index + 1
                    var closed = false
                    while scan < count {
                        let inner = line[scan]
                        if inner == "\\", scan + 1 < count, "\"\\$`".contains(line[scan + 1]) {
                            value.append(line[scan + 1])
                            scan += 2
                        } else if inner == "\"" {
                            closed = true
                            break
                        } else {
                            value.append(inner)
                            scan += 1
                        }
                    }
                    guard closed else { return (words, wordStart) }
                    index = scan + 1
                default:
                    value.append(character)
                    index += 1
                }
            }
            words.append(Word(range: wordStart..<min(index, count), value: value, isQuoted: isQuoted))
        }
        return (words, nil)
    }

    /// What a tap on a quoted or escaped word opens.
    enum Reading: Equatable {
        /// The path the word names, and the word.
        case path(TerminalPreviewCandidate, Word)
        /// The word is quoted but names no one file (`"$f notes.txt"`): nothing opens, not a part of it either.
        case notAPath
    }

    /// How the quoted or escaped word at `offset` of `line` reads, or nil when the word there has no quoting or its
    /// quote never closes, which the plain logic takes. The line is read from the word's own start first, then from
    /// each earlier word's, nearest first: a quote earlier on the line that doesn't pair up (an apostrophe in prose)
    /// doesn't swallow the path, and a start inside a quoted path leaves a quote unclosed, so it isn't taken. A
    /// space a backslash escapes is no word's start.
    static func reading(at offset: Int, in line: [Character]) -> Reading? {
        guard line.indices.contains(offset), !line[offset].isWhitespace else { return nil }
        var starts = [0]
        for index in stride(from: 1, through: offset, by: 1)
        where line[index - 1].isWhitespace && !line[index].isWhitespace && !(index >= 2 && line[index - 2] == "\\") {
            starts.append(index)
        }
        for start in starts.reversed() {
            guard let word = words(in: line, from: start).words.first(where: { $0.range.contains(offset) }),
                  word.isQuoted
            else { continue }
            guard let candidate = TerminalPreviewTapTarget.candidate(for: word.value), candidate.path != nil else {
                return .notAPath
            }
            return .path(candidate, word)
        }
        return nil
    }

    /// The line of `grid` the cell `cell` is on, joined over the rows it runs onto (a row whose last column isn't
    /// blank goes on into the next, as a soft wrap or a recapture cut at the pane's edge leaves it), with each
    /// character's cell.
    static func logicalLine(at cell: Cell, grid: [[Character?]]) -> [(character: Character, cell: Cell)] {
        guard grid.indices.contains(cell.row), let columns = grid.first?.count, columns > 0 else { return [] }
        func runsOn(_ row: Int) -> Bool {
            grid.indices.contains(row) && grid[row].count == columns && grid[row][columns - 1].map { $0 != " " } ?? true
        }
        var first = cell.row
        while first > 0, runsOn(first - 1) { first -= 1 }
        var last = cell.row
        while last + 1 < grid.count, runsOn(last) { last += 1 }
        var line: [(Character, Cell)] = []
        for row in first...last {
            var cells = grid[row]
            // The line's own end: the spaces padding its last row aren't part of it.
            if row == last { while let tail = cells.last, tail == " " { cells.removeLast() } }
            for (column, character) in cells.enumerated() {
                if let character { line.append((character, Cell(row: row, column: column))) }
            }
        }
        return line
    }

    /// What a tap on the cell `cell` of `grid` opens when it is on a quoted or escaped word: its path, with the cells
    /// the printed word takes, or nothing (`notAPath`).
    static func target(at cell: Cell, grid: [[Character?]]) -> Target? {
        let line = logicalLine(at: cell, grid: grid)
        guard let offset = line.firstIndex(where: { $0.cell == cell }),
              let reading = reading(at: offset, in: line.map(\.character))
        else { return nil }
        switch reading {
        case .notAPath:
            return .notAPath
        case .path(let candidate, let word):
            return .path(candidate, start: line[word.range.lowerBound].cell, end: line[word.range.upperBound - 1].cell)
        }
    }

    enum Target {
        case path(TerminalPreviewCandidate, start: Cell, end: Cell)
        case notAPath
    }
}
