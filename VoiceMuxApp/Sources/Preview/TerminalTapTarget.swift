import Foundation

/// What a press on the terminal's text is on: a file or local address to preview, or a web address, with the
/// cells it takes, joined over the rows it wraps onto. A press highlights those cells, a tap opens it, and a long
/// press selects them.
struct TerminalTapTarget: Equatable {
    typealias Cell = TerminalPreviewTapTarget.Cell

    enum Kind: Equatable {
        case preview(TerminalPreviewCandidate)
        case web(TerminalWebLink.Match)
    }

    /// Inclusive first and last cells, in the rows the selection reported (the viewport's).
    struct Span: Equatable {
        let start: Cell
        let end: Cell
    }

    /// The cells of one row a target takes, inclusive, in the selection's rows.
    struct Segment: Equatable {
        let row: Int
        let columns: ClosedRange<Int>
    }

    let kind: Kind
    /// The path or address as one line, for copying.
    let text: String
    /// Nil when the selection gave no cells.
    let span: Span?
    /// The cells it takes on each of its rows, without the indent a program gave the rows it wrapped onto.
    var segments: [Segment] = []

    var previewCandidate: TerminalPreviewCandidate? {
        guard case .preview(let candidate) = kind else { return nil }
        return candidate
    }

    var webLink: TerminalWebLink.Match? {
        guard case .web(let match) = kind else { return nil }
        return match
    }

    /// What opens it: the preview, or the address in the drawer's web view.
    var candidate: TerminalPreviewCandidate {
        switch kind {
        case .preview(let candidate): candidate
        case .web(let match): TerminalPreviewCandidate(web: match)
        }
    }

    /// The target of the word Ghostty found from `start` to `end` (a link's text when it matched one, with the
    /// destination a program gave it as `explicitTarget`). `rows` are the screen's rows, top first; `columns`
    /// its width. Nil when the word is neither a path nor an address.
    static func resolve(
        word: String,
        explicitTarget: String? = nil,
        from start: Cell?,
        to end: Cell?,
        rows: [String]?,
        columns: Int
    ) -> TerminalTapTarget? {
        guard var target = resolveText(
            word: word, explicitTarget: explicitTarget, from: start, to: end, rows: rows, columns: columns
        ) else { return nil }
        if target.segments.isEmpty, let span = target.span {
            target.segments = segments(of: span, grid: nil, shift: 0, columns: columns)
        }
        return target
    }

    /// The screen's text rows, `gridRows` from GhosttyKit, in the rows a selection's cells name: those count from
    /// the view's top, where the rows drawn above the tmux grid (`topOverscanRows`, under the top bars) come first,
    /// while GhosttyKit's text starts at the grid. The rows above stand blank here.
    static func viewRows(_ gridRows: [String], topOverscanRows: Int) -> [String] {
        Array(repeating: "", count: max(0, topOverscanRows)) + gridRows
    }

    /// Each row's part of `span`: from its start on the first row, from where the text starts on the others (past
    /// the indent or box border a program gives the rows it wraps onto, as Ink does), to where the row's text ends
    /// or, on the last row, the span's end. Row `r` of the span is row `r + shift` of `grid`, the screen's text,
    /// when that is known.
    static func segments(of span: Span, grid: [[Character?]]?, shift: Int, columns: Int) -> [Segment] {
        guard span.start.row < span.end.row else {
            return [Segment(row: span.start.row, columns: span.start.column...max(span.start.column, span.end.column))]
        }
        let lastColumn = max(columns - 1, span.start.column)
        return (span.start.row...span.end.row).map { row in
            var first = span.start.column
            let gridRow = grid.flatMap { grid in grid.indices.contains(row + shift) ? grid[row + shift] : nil }
            if row != span.start.row {
                first = gridRow?.firstIndex { !TerminalPreviewTapTarget.isIndent($0) } ?? 0
            }
            let last = row == span.end.row
                ? span.end.column
                : min(gridRow.flatMap(TerminalPreviewTapTarget.textEnd(of:)) ?? lastColumn, lastColumn)
            return Segment(row: row, columns: min(first, last)...last)
        }
    }

    private static func resolveText(
        word: String,
        explicitTarget: String? = nil,
        from start: Cell?,
        to end: Cell?,
        rows: [String]?,
        columns: Int
    ) -> TerminalTapTarget? {
        let reported = start.flatMap { start in end.map { TerminalPreviewTapTarget.ordered(start, $0) } }
            .map { Span(start: $0.0, end: $0.1) }
        if let explicitTarget {
            return explicitTargetText(word: word, explicitTarget: explicitTarget, span: reported)
        }
        var word = word
        if let reported, let rows, columns > 0 {
            let grid = rows.map { TerminalPreviewTapTarget.cells(of: $0, columns: columns) }
            if let shift = TerminalPreviewTapTarget.rowShift(
                of: word, from: reported.start, to: reported.end, grid: grid
            ) {
                let printed = Printed(grid: grid, shift: shift, columns: columns, reported: reported)
                switch printed.read(word) {
                case .settled(let target): return target
                case .word(let read): word = read
                }
            }
        }
        return TerminalPreviewTapTarget.candidate(for: word).map {
            TerminalTapTarget(kind: .preview($0), text: $0.selectionText, span: reported)
        }
    }

    /// A link the terminal marked (OSC 8): its address, or a path it names.
    private static func explicitTargetText(word: String, explicitTarget: String, span: Span?) -> TerminalTapTarget? {
        if let url = TerminalExternalLink.url(selection: word, explicitTarget: explicitTarget) {
            return TerminalTapTarget(
                kind: .web(TerminalWebLink.Match(printed: explicitTarget, url: url)), text: explicitTarget, span: span
            )
        }
        return TerminalPreviewTapTarget.candidate(for: word, explicitTarget: explicitTarget).map {
            TerminalTapTarget(kind: .preview($0), text: word, span: span)
        }
    }

    /// What the screen's rows say about a tapped word: a target, or that nothing opens, or the word to try as a path.
    private enum Reading {
        case settled(TerminalTapTarget?)
        case word(String)
    }

    /// The tapped word where the rows print it: `shift` rows from the cells the selection reported.
    private struct Printed {
        let grid: [[Character?]]
        let shift: Int
        let columns: Int
        let first: Cell
        let last: Cell

        init(grid: [[Character?]], shift: Int, columns: Int, reported: Span) {
            self.grid = grid
            self.shift = shift
            self.columns = columns
            first = Cell(row: reported.start.row + shift, column: reported.start.column)
            last = Cell(row: reported.end.row + shift, column: reported.end.column)
        }

        /// A target from `start` to `end` in the printed rows, reported in the selection's rows.
        func target(_ kind: Kind, text: String, from start: Cell, to end: Cell) -> TerminalTapTarget {
            let span = Span(
                start: Cell(row: start.row - shift, column: start.column),
                end: Cell(row: end.row - shift, column: end.column)
            )
            return TerminalTapTarget(
                kind: kind, text: text, span: span,
                segments: TerminalTapTarget.segments(of: span, grid: grid, shift: shift, columns: columns)
            )
        }

        func read(_ word: String) -> Reading {
            if let reading = addressOrShellPath() { return reading }
            // A word in a run of path characters with shell syntax in it, as `$f-600.png` is in
            // `/a/$f-600.png`, names no one file.
            if TerminalPreviewTapTarget.hasShellSyntax(
                TerminalPreviewTapTarget.pathRun(from: first, to: last, grid: grid)
            ) {
                return .settled(nil)
            }
            if let cut = sentenceCut() { return .word(cut) }
            // A path, with the rows a program wrapped it onto. A word that's only part of what the rows join
            // is never opened alone: what it opens is the whole, or nothing.
            if let joined = TerminalPreviewTapTarget.hardWrappedSpan(word, from: first, to: last, grid: grid),
               joined.text != word {
                guard let candidate = TerminalPreviewTapTarget.candidate(for: joined.text) else { return .settled(nil) }
                return .settled(
                    target(.preview(candidate), text: candidate.selectionText, from: joined.start, to: joined.end)
                )
            }
            return .word(word)
        }

        /// An address, which runs through characters a word stops at (`:`, `?`, `(`); a local one previews through
        /// the server, as a printed `localhost:3000` does. Then a path a shell reads through quotes or
        /// backslashes, spaces and all: `'~/a b.txt'`, `a\ b.txt`, `~/'Bob'"'"'s.txt'`.
        private func addressOrShellPath() -> Reading? {
            if let located = TerminalWebLink.located(at: first, grid: grid) {
                let local = TerminalPreviewLocalhostTarget(selection: located.match.printed) == nil
                    ? nil : TerminalPreviewCandidate(selection: located.match.printed)
                return .settled(target(
                    local.map(Kind.preview) ?? .web(located.match), text: located.match.printed,
                    from: located.start, to: located.end
                ))
            }
            switch TerminalShellWord.target(at: first, grid: grid) {
            case .path(let candidate, let start, let end):
                return .settled(target(.preview(candidate), text: candidate.selectionText, from: start, to: end))
            case .notAPath:
                // A quoted word naming no one file: no part of it opens.
                return .settled(nil)
            case nil:
                return nil
            }
        }

        /// A word Ghostty joined over a soft wrap that is a sentence's end and the next's start (`directory.` then
        /// `The`) is the first sentence's last word alone.
        private func sentenceCut() -> String? {
            guard first.row < last.row else { return nil }
            for row in first.row..<last.row where grid.indices.contains(row + 1) {
                let next = Array(grid[row + 1].drop { $0 == " " })
                guard TerminalPreviewTapTarget.isSentenceBreak(
                    rowEndingWith: grid[row][columns - 1], nextRowStartingWith: next
                ) else { continue }
                return (first.row...row).map { line in
                    String(grid[line][(line == first.row ? first.column : 0)...].compactMap { $0 })
                }.joined()
            }
            return nil
        }
    }
}

extension TerminalPreviewCandidate {
    /// The path or address as the preview names it, for copying.
    var selectionText: String {
        switch target {
        case .file(let path): path.value
        case .localhost(let target): target.url.absoluteString
        case .web(let match): match.printed
        }
    }
}
