import Foundation

/// What a tap on the terminal's text opens: a file path or a local web address printed there. Stricter than a
/// selection's Preview action, since a tap that finds nothing brings the keyboard up instead.
enum TerminalPreviewTapTarget {
    /// Punctuation that ends a sentence, trimmed from a word's end, and a shell's `&` or `&&` glued to a command's
    /// last word (`./build.sh&`). An address keeps an `&` in its query: it is found whole before this applies.
    private static let trailingPunctuation: Set<Character> = [".", ",", ":", ";", "!", "?", ")", "]", "'", "\"", "&"]

    /// The preview a tap on `word` opens, if it reads as a file path or a local web address.
    /// `explicitTarget` is a hyperlink's destination the program printed (OSC 8), which is taken as it is.
    static func candidate(for word: String, explicitTarget: String? = nil) -> TerminalPreviewCandidate? {
        if let explicitTarget {
            return TerminalPreviewCandidate(selection: word, explicitTarget: explicitTarget)
        }
        var value = Substring(word.trimmingCharacters(in: .whitespacesAndNewlines))
        while let first = value.first, "\"'([<`".contains(first) { value.removeFirst() }
        while let last = value.last, trailingPunctuation.contains(last) { value.removeLast() }
        if let localhost = TerminalPreviewLocalhostTarget(selection: String(value)) {
            return TerminalPreviewCandidate(selection: localhost.url.absoluteString)
        }
        // A `grep -n` match or a compiler location, `path:42:7: error`, names the path before its first colon.
        let path = String(value.prefix { $0 != ":" })
        guard looksLikePath(path) else { return nil }
        return TerminalPreviewCandidate(selection: path)
    }

    /// One-letter capital extensions files have: C++ (`.C`, `.H`), R, assembly (`.S`), and the like.
    private static let singleCapitalExtensions: Set<String> = ["C", "H", "R", "S", "M", "D", "F", "Z"]

    /// Whether a row ending `end` (its last column) and the next row starting `start` (past any indent) are a
    /// sentence's end and the next's start, not a path a wrap cut: punctuation ending the row, then a capital starting
    /// a word (`directory.` then `I'm` or `The`). Rows like these aren't joined.
    static func isSentenceBreak(rowEndingWith end: Character?, nextRowStartingWith start: [Character?]) -> Bool {
        guard let end, ".!?,;:".contains(end), let capital = start.first ?? nil, capital.isUppercase else { return false }
        guard start.count > 1, let following = start[1] else { return true }
        return following.isLetter || following == "'" || following == "\u{2019}" || following.isWhitespace
    }

    static func looksLikePath(_ path: String) -> Bool {
        // `~/` names the server user's home; `~user` and a bare `~` aren't opened.
        if path.hasPrefix("~/") { return looksLikePath("/" + path.dropFirst(2)) }
        guard !path.isEmpty, !path.contains(":"), !path.hasPrefix("~"), !path.hasPrefix("-"),
              !hasShellSyntax(path)
        else { return false }
        if path.hasPrefix("/") { return path.count > 1 && !path.hasSuffix("/") }
        let name = (path as NSString).lastPathComponent
        let fileExtension = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        let hasExtension = !fileExtension.isEmpty && fileExtension.count <= 12
            && fileExtension.contains(where: \.isLetter) && !stem.isEmpty
        if path.contains("/") {
            // `src/main.swift`, `./build.sh`, `docs/README`; not `and/or` or `1/2`.
            guard !path.hasSuffix("/") else { return false }
            return hasExtension || path.hasPrefix("./") || path.hasPrefix("../")
                || path.split(separator: "/").count > 2
                || name.first?.isUppercase == true
        }
        // A bare name needs a real extension: `README.md`, not `v1.2`, `e.g` or `...`; a one-letter one is lower case
        // (`main.c`) or a capital one in use (`analysis.R`), not the `I` of `directory.I` a sentence's wrap joins.
        let realExtension = fileExtension.count != 1 || fileExtension.first?.isLowercase == true
            || singleCapitalExtensions.contains(fileExtension)
        return hasExtension && realExtension && stem.count >= 2 && stem.contains(where: \.isLetter)
    }

    /// Whether `text` has shell syntax a printed command's path can't be opened through: a variable (`$f`), a glob
    /// (`*.png`, `?`, `[ab]`), a brace list or a substitution, which name no one file. Punctuation ending a sentence
    /// (`setup.md?`) isn't.
    static func hasShellSyntax(_ text: String) -> Bool {
        var value = Substring(text)
        while let last = value.last, trailingPunctuation.contains(last) { value.removeLast() }
        return value.contains { "$*?[]{}`\\".contains($0) }
    }

    // MARK: Paths a program wrapped

    /// A cell of the screen's text: its row from the top of the screen and its column.
    struct Cell: Equatable {
        let row: Int
        let column: Int
    }

    /// The part of a link Ghostty matched that is the path a shell reads. Ghostty's path pattern runs on over a
    /// space into the next run of path characters, for a path with spaces in it, and `&` and `;` are path
    /// characters to it, so `cd ~/Development/scratch && ls` matches as `~/Development/scratch && ls`. The link
    /// ends before the first word made only of shell operator characters.
    static func linkTextBeforeShellOperator(_ text: String) -> String {
        let words = text.split(separator: " ", omittingEmptySubsequences: false)
        guard let cut = words.dropFirst().firstIndex(where: { word in
            !word.isEmpty && word.allSatisfy { "&;|<>".contains($0) }
        }) else { return text }
        return words[..<cut].joined(separator: " ")
    }

    /// Characters a printed path runs through; anything else ends it.
    static func isPathCharacter(_ character: Character) -> Bool {
        !character.isWhitespace && !"\"'`()[]{}<>|,;│".contains(character)
    }

    /// The word Ghostty found from `start` to `end` (inclusive cells; Ghostty already joins rows a soft wrap
    /// continues), with the parts of it a program wrapped onto other rows itself, as Ink does: a row whose last
    /// column holds path characters runs on into the path characters starting the next row, after any indent.
    /// `rows` are the screen's rows, top first; `columns` its width. Nil when nothing joins.
    static func hardWrappedWord(
        _ word: String,
        from start: Cell,
        to end: Cell,
        rows: [String],
        columns: Int
    ) -> String? {
        guard columns > 0 else { return nil }
        let grid = rows.map { cells(of: $0, columns: columns) }
        let (first, last) = ordered(start, end)
        guard let shift = rowShift(of: word, from: first, to: last, grid: grid),
              let joined = hardWrappedSpan(
                  word,
                  from: Cell(row: first.row + shift, column: first.column),
                  to: Cell(row: last.row + shift, column: last.column),
                  grid: grid
              ),
              joined.text != word
        else { return nil }
        return joined.text
    }

    static func ordered(_ start: Cell, _ end: Cell) -> (Cell, Cell) {
        start.row < end.row || (start.row == end.row && start.column <= end.column) ? (start, end) : (end, start)
    }

    /// How many rows below the reported ones `word` actually sits in `grid`: the rows a selection's cells name
    /// can be a row or two off the screen's text while it is scrolled. Nil when it isn't near.
    static func rowShift(of word: String, from first: Cell, to last: Cell, grid: [[Character?]]) -> Int? {
        guard let columns = grid.first?.count, first.column < columns, !word.isEmpty else { return nil }
        let shown = word.prefix(columns - first.column).count
        return [0, 1, -1, 2, -2].first { shift in
            let row = first.row + shift
            guard grid.indices.contains(row), grid.indices.contains(last.row + shift) else { return false }
            return grid[row][first.column...].compactMap { $0 }.prefix(shown).elementsEqual(word.prefix(shown))
        }
    }

    /// The run of path characters on `grid` that holds the word from `first` to `last`, over the rows a soft wrap
    /// carried it onto: what a word Ghostty stopped short of (at a `$`) is part of.
    static func pathRun(from first: Cell, to last: Cell, grid: [[Character?]]) -> String {
        guard grid.indices.contains(first.row), grid.indices.contains(last.row) else { return "" }
        let firstRow = grid[first.row]
        let lastRow = grid[last.row]
        guard firstRow.indices.contains(first.column), lastRow.indices.contains(last.column) else { return "" }
        var start = first.column
        while start > 0, firstRow[start - 1].map(isPathCharacter) ?? true { start -= 1 }
        var end = last.column
        while end + 1 < lastRow.count, lastRow[end + 1].map(isPathCharacter) ?? true { end += 1 }
        if first.row == last.row { return text(firstRow[start...end]) }
        let middle = grid[(first.row + 1)..<last.row].map { text($0[...]) }.joined()
        return text(firstRow[start...]) + middle + text(lastRow[...end])
    }

    /// `word`, from `first` to `last` of `grid`, joined with the rows a program wrapped it onto, with the cells
    /// the whole takes. A join at a row that stops short of the screen's edge (inside a box, or a column short of
    /// it, as Claude Code's questions wrap) is kept only when the whole reads as a path.
    static func hardWrappedSpan(
        _ word: String,
        from first: Cell,
        to last: Cell,
        grid: [[Character?]]
    ) -> (text: String, start: Cell, end: Cell)? {
        guard let joined = hardWrappedSpan(word, from: first, to: last, grid: grid, atScreenEdgeOnly: false) else {
            return nil
        }
        guard joined.joinedShortRow, candidate(for: joined.text) == nil else {
            return (joined.text, joined.start, joined.end)
        }
        return hardWrappedSpan(word, from: first, to: last, grid: grid, atScreenEdgeOnly: true)
            .map { ($0.text, $0.start, $0.end) }
    }

    private static func hardWrappedSpan(
        _ word: String,
        from first: Cell,
        to last: Cell,
        grid: [[Character?]],
        atScreenEdgeOnly: Bool
    ) -> (text: String, start: Cell, end: Cell, joinedShortRow: Bool)? {
        // A word that isn't a path's (the indent of a row a program wrapped onto) joins nothing.
        guard let columns = grid.first?.count, columns > 0,
              grid.indices.contains(first.row), grid.indices.contains(last.row),
              word.first.map(isPathCharacter) == true
        else { return nil }
        var joinedShortRow = false
        var prefix = ""
        var row = first.row
        var column = first.column
        // Backward: the word starts its row (past an indent), and the row above runs to its edge in path
        // characters.
        while row > 0, grid[row][..<column].allSatisfy(isIndent),
              let end = wrapColumn(ofRow: row - 1, grid: grid, atScreenEdgeOnly: atScreenEdgeOnly),
              grid[row - 1][end].map(isPathCharacter) == true,
              !isSentenceBreak(rowEndingWith: grid[row - 1][end], nextRowStartingWith: Array(grid[row][column...])) {
            var startColumn = end
            while startColumn > 0, grid[row - 1][startColumn - 1].map(isPathCharacter) ?? true { startColumn -= 1 }
            let part = text(grid[row - 1][startColumn...end])
            if end != columns - 1 {
                guard part.contains("/") else { break }
                joinedShortRow = true
            }
            prefix = part + prefix
            row -= 1
            column = startColumn
        }
        let start = Cell(row: row, column: column)

        var suffix = ""
        row = last.row
        column = last.column
        // Forward: the word runs to its row's edge, and the next row starts (past an indent) with path characters.
        while row + 1 < grid.count,
              column == columns - 1
                || column == wrapColumn(ofRow: row, grid: grid, atScreenEdgeOnly: atScreenEdgeOnly) {
            let next = grid[row + 1]
            guard let runStart = next.firstIndex(where: { !isIndent($0) }),
                  next[runStart].map(isPathCharacter) == true,
                  !isSentenceBreak(rowEndingWith: grid[row][column], nextRowStartingWith: Array(next[runStart...]))
            else { break }
            if column != columns - 1 {
                var partStart = column
                while partStart > 0, grid[row][partStart - 1].map(isPathCharacter) ?? true { partStart -= 1 }
                guard text(grid[row][partStart...column]).contains("/") else { break }
                joinedShortRow = true
            }
            var runEnd = runStart
            while runEnd + 1 < columns, next[runEnd + 1].map(isPathCharacter) ?? true { runEnd += 1 }
            suffix += text(next[runStart...runEnd])
            row += 1
            column = runEnd
        }
        return (prefix + word + suffix, start, Cell(row: row, column: column), joinedShortRow)
    }

    /// What a program draws before the rows it wraps text onto: spaces, and a box's border (`│` and the other
    /// box-drawing characters).
    static func isIndent(_ cell: Character?) -> Bool {
        guard let cell else { return false }
        if cell == " " { return true }
        guard let scalar = cell.unicodeScalars.first, cell.unicodeScalars.count == 1 else { return false }
        return (0x2500...0x257F).contains(scalar.value)
    }

    /// The last column of a row's text, before the spaces or border after it.
    static func textEnd(of row: [Character?]) -> Int? {
        row.lastIndex { !isIndent($0) }
    }

    /// The column where a row's text meets its edge, so a word there may run on into the next row: the screen's
    /// last column, or, inside a box or a margin, the column the text around it reaches, or one short of it (Ink
    /// cuts a long word a column early). Nil when the row stops short of that.
    /// `continues` is what the text running on is made of: path characters, or an address's.
    static func wrapColumn(
        ofRow row: Int,
        grid: [[Character?]],
        atScreenEdgeOnly: Bool,
        continues: (Character) -> Bool = isPathCharacter
    ) -> Int? {
        let cells = grid[row]
        guard let lastColumn = cells.indices.last else { return nil }
        if cells[lastColumn].map(continues) == true { return lastColumn }
        guard !atScreenEdgeOnly, let end = textEnd(of: cells) else { return nil }
        let edge = ((row - 2)...(row + 2))
            .filter { $0 != row && grid.indices.contains($0) }
            .compactMap { textEnd(of: grid[$0]) }
            .max()
        guard let edge, (edge - 1)...edge ~= end else { return nil }
        return end
    }

    /// A row's cells, `columns` of them: a wide character's second cell is nil, and the row is padded with
    /// spaces.
    static func cells(of row: String, columns: Int) -> [Character?] {
        var cells: [Character?] = []
        cells.reserveCapacity(columns)
        for character in row {
            cells.append(character)
            if cellWidth(of: character) == 2 { cells.append(nil) }
        }
        if cells.count < columns { cells += Array(repeating: " ", count: columns - cells.count) }
        return Array(cells.prefix(columns))
    }

    private static func text(_ cells: ArraySlice<Character?>) -> String {
        String(cells.compactMap { $0 })
    }

    /// Cells a character takes: two for East Asian wide characters and emoji, else one.
    static func cellWidth(of character: Character) -> Int {
        if character.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation }) { return 2 }
        guard let scalar = character.unicodeScalars.first else { return 1 }
        switch scalar.value {
        case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
             0xA000...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60,
             0xFFE0...0xFFE6, 0x20000...0x3FFFD:
            return 2
        default:
            return 1
        }
    }

    /// What a tap on `word` previews, with the rows a program wrapped it onto: the joined path when it reads as
    /// one, else the word alone.
    static func candidate(
        for word: String,
        from start: Cell?,
        to end: Cell?,
        rows: [String]?,
        columns: Int
    ) -> TerminalPreviewCandidate? {
        TerminalTapTarget.resolve(word: word, from: start, to: end, rows: rows, columns: columns)?.previewCandidate
    }
}

