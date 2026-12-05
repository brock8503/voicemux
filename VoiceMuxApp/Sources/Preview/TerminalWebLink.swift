import Foundation

/// A web address the terminal printed, found from a tapped cell: the run of URL characters around the cell, joined
/// over the rows it wraps onto, and the `http://` or `https://` address in that run that covers the cell.
///
/// A run continues onto the next row when it fills its row's last column and the next row starts, past any
/// indent, with URL characters. That covers a terminal's soft wrap (full rows, no indent) and a program that
/// breaks its own lines, as Ink does (full rows, the rows after indented).
enum TerminalWebLink {
    typealias Cell = TerminalPreviewTapTarget.Cell

    /// An address found: as printed, for showing, and as a URL, for loading (which may percent-encode it).
    struct Match: Equatable, Sendable {
        let printed: String
        let url: URL
    }

    /// The characters an address runs through: printable ASCII but space and those RFC 3986 leaves out.
    static func isURLCharacter(_ character: Character) -> Bool {
        guard let ascii = character.asciiValue, ascii > 0x20, ascii < 0x7F else { return false }
        return !"\"<>\\^`{|}".contains(character)
    }

    /// The address printed at `cell`, if the cell is part of one. `rows` are the screen's rows, top first;
    /// `columns` its width.
    static func match(at cell: Cell, rows: [String], columns: Int) -> Match? {
        guard columns > 0, rows.indices.contains(cell.row), (0..<columns).contains(cell.column) else { return nil }
        let grid = rows.map { TerminalPreviewTapTarget.cells(of: $0, columns: columns) }
        guard let tapped = grid[cell.row][cell.column], isURLCharacter(tapped) else { return nil }
        let isPart: (Character?) -> Bool = { $0.map(isURLCharacter) ?? false }

        // Back to the run's start, over the rows it continues from.
        var row = cell.row
        var start = cell.column
        while start > 0, isPart(grid[row][start - 1]) { start -= 1 }
        let tappedRowBefore = grid[cell.row][start..<cell.column].compactMap { $0 }
        var before: [Character] = []
        while row > 0, grid[row][..<start].allSatisfy({ $0 == " " }), isPart(grid[row - 1][columns - 1]) {
            var previousStart = columns - 1
            while previousStart > 0, isPart(grid[row - 1][previousStart - 1]) { previousStart -= 1 }
            before = grid[row - 1][previousStart...].compactMap { $0 } + before
            row -= 1
            start = previousStart
        }
        let head = grid[cell.row][cell.column...].prefix { isPart($0) }.compactMap { $0 }
        let offset = before.count + tappedRowBefore.count

        // On to its end, over the rows it continues onto.
        var run = before + tappedRowBefore + head
        row = cell.row
        var end = cell.column + head.count - 1
        while end == columns - 1, row + 1 < grid.count {
            let next = grid[row + 1]
            guard let runStart = next.firstIndex(where: { $0 != " " }), isPart(next[runStart]) else { break }
            let part = next[runStart...].prefix { isPart($0) }
            run += part.compactMap { $0 }
            row += 1
            end = runStart + part.count - 1
        }
        return match(in: run, covering: offset)
    }

    /// The `http(s)` address in `run` that covers the character at `offset`, trimmed as address detectors trim.
    static func match(in run: [Character], covering offset: Int) -> Match? {
        let text = String(run).lowercased()
        let characters = Array(text)
        var starts: [Int] = []
        for scheme in ["http://", "https://"] {
            var searchFrom = text.startIndex
            while let found = text.range(of: scheme, range: searchFrom..<text.endIndex) {
                starts.append(text.distance(from: text.startIndex, to: found.lowerBound))
                searchFrom = found.upperBound
            }
        }
        starts.sort()
        for (index, start) in starts.enumerated() {
            let limit = index + 1 < starts.count ? starts[index + 1] : characters.count
            let candidate = trimmed(run[start..<limit])
            guard offset >= start, offset < start + candidate.count else { continue }
            let value = String(candidate)
            guard let url = URL(string: value),
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  let host = url.host, !host.isEmpty
            else { return nil }
            return Match(printed: value, url: url)
        }
        return nil
    }

    private static let openingBracket: [Character: Character] = [")": "(", "]": "["]

    /// `address` without the punctuation that ends a sentence around it, nor closing brackets it never opened.
    static func trimmed(_ address: ArraySlice<Character>) -> ArraySlice<Character> {
        var value = address
        while let last = value.last {
            if ".,:;!?'\"*".contains(last) {
                value.removeLast()
            } else if let open = Self.openingBracket[last],
                      value.filter({ $0 == last }).count > value.filter({ $0 == open }).count {
                value.removeLast()
            } else {
                break
            }
        }
        return value
    }
}
