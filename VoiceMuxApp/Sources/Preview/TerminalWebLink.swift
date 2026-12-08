import Foundation

/// A web address the terminal printed, found from a tapped cell: the run of URL characters around the cell, joined
/// over the rows it wraps onto, and the `http://` or `https://` address in that run that covers the cell, or the
/// whole run when it is a local address with no scheme (`localhost:5173`).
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
        guard columns > 0 else { return nil }
        return located(at: cell, grid: rows.map { TerminalPreviewTapTarget.cells(of: $0, columns: columns) })?.match
    }

    /// The address at `cell` of `grid` (rows of cells, as `TerminalPreviewTapTarget.cells(of:columns:)` makes
    /// them), with its first and last cells.
    static func located(at cell: Cell, grid: [[Character?]]) -> (match: Match, start: Cell, end: Cell)? {
        guard let columns = grid.first?.count, columns > 0, grid.indices.contains(cell.row),
              (0..<columns).contains(cell.column),
              let tapped = grid[cell.row][cell.column], isURLCharacter(tapped)
        else { return nil }
        let isPart: (Character?) -> Bool = { $0.map(isURLCharacter) ?? false }
        func run(of row: Int, from start: Int) -> [(Character, Cell)] {
            grid[row][start...].enumerated().prefix { isPart($0.element) }
                .compactMap { offset, character in character.map { ($0, Cell(row: row, column: start + offset)) } }
        }

        // Back to the run's start, over the rows it continues from.
        var row = cell.row
        var start = cell.column
        while start > 0, isPart(grid[row][start - 1]) { start -= 1 }
        var cells = run(of: row, from: start)
        while row > 0, grid[row][..<start].allSatisfy(TerminalPreviewTapTarget.isIndent),
              let end = wrapColumn(ofRow: row - 1, grid: grid), isPart(grid[row - 1][end]),
              end == columns - 1 || continuesAnAddress(cells.lazy.filter { $0.1.row == row }.map(\.0)) {
            var previousStart = end
            while previousStart > 0, isPart(grid[row - 1][previousStart - 1]) { previousStart -= 1 }
            cells = run(of: row - 1, from: previousStart) + cells
            row -= 1
            start = previousStart
        }
        guard let offset = cells.firstIndex(where: { $0.1 == cell }) else { return nil }

        // On to its end, over the rows it continues onto.
        row = cell.row
        while let last = cells.last?.1, last.row == row, row + 1 < grid.count,
              last.column == columns - 1 || last.column == wrapColumn(ofRow: row, grid: grid) {
            let next = grid[row + 1]
            guard let runStart = next.firstIndex(where: { !TerminalPreviewTapTarget.isIndent($0) }),
                  isPart(next[runStart])
            else { break }
            let continuation = run(of: row + 1, from: runStart)
            guard last.column == columns - 1 || continuesAnAddress(continuation.map(\.0)) else { break }
            cells += continuation
            row += 1
        }
        guard let found = match(in: cells.map(\.0), covering: offset) else { return nil }
        return (found.match, cells[found.range.lowerBound].1, cells[found.range.upperBound - 1].1)
    }

    /// The column where a row's address meets its edge and may run on into the next row (see
    /// `TerminalPreviewTapTarget.wrapColumn`).
    private static func wrapColumn(ofRow row: Int, grid: [[Character?]]) -> Int? {
        TerminalPreviewTapTarget.wrapColumn(ofRow: row, grid: grid, atScreenEdgeOnly: false, continues: isURLCharacter)
    }

    /// Whether the run a row starts with reads as more of an address, not a word after one: a row that stops short
    /// of the screen's edge (inside a box) joins the next only then.
    private static func continuesAnAddress<Run: Sequence<Character>>(_ run: Run) -> Bool {
        run.contains { "/?=&#%.".contains($0) }
    }

    /// The `http(s)` address in `run` that covers the character at `offset`, trimmed as address detectors trim,
    /// with the characters of `run` it takes.
    static func match(in run: [Character], covering offset: Int) -> (match: Match, range: Range<Int>)? {
        let text = String(run).lowercased()
        var starts: [Int] = []
        for scheme in ["http://", "https://"] {
            var searchFrom = text.startIndex
            while let found = text.range(of: scheme, range: searchFrom..<text.endIndex) {
                starts.append(text.distance(from: text.startIndex, to: found.lowerBound))
                searchFrom = found.upperBound
            }
        }
        starts.sort()
        if starts.isEmpty { return localMatch(in: run, covering: offset) }
        for (index, start) in starts.enumerated() {
            let limit = index + 1 < starts.count ? starts[index + 1] : run.count
            let candidate = trimmed(run[start..<limit])
            guard offset >= start, offset < start + candidate.count else { continue }
            let value = String(candidate)
            guard let url = URL(string: value),
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  let host = url.host, !host.isEmpty
            else { return nil }
            return (Match(printed: value, url: url), start..<(start + candidate.count))
        }
        return nil
    }

    /// Opening punctuation a bare local address can follow: `(localhost:3000)`.
    private static let leadingPunctuation: Set<Character> = ["(", "[", "'"]

    /// A local address printed with no scheme, as dev servers print one: `localhost:5173`, `127.0.0.1:8080/app`.
    /// The run is all of it, past opening and closing punctuation; `12:30` or `a:b` is none.
    static func localMatch(in run: [Character], covering offset: Int) -> (match: Match, range: Range<Int>)? {
        var start = 0
        while start < run.count, leadingPunctuation.contains(run[start]) { start += 1 }
        let candidate = trimmed(run[start...])
        guard offset >= start, offset < start + candidate.count else { return nil }
        let value = String(candidate)
        guard let colon = value.firstIndex(of: ":"),
              !value[value.index(after: colon)...].prefix(while: { $0 != "/" && $0 != "?" && $0 != "#" }).isEmpty,
              value[value.index(after: colon)...].prefix(while: { $0 != "/" && $0 != "?" && $0 != "#" })
                .allSatisfy({ $0.isASCII && $0.isNumber }),
              let local = TerminalPreviewLocalhostTarget(selection: value)
        else { return nil }
        return (Match(printed: value, url: local.url), start..<(start + candidate.count))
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
