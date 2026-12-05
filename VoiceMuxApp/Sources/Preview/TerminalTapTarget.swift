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

    let kind: Kind
    /// The path or address as one line, for copying.
    let text: String
    /// Nil when the selection gave no cells.
    let span: Span?

    var previewCandidate: TerminalPreviewCandidate? {
        guard case .preview(let candidate) = kind else { return nil }
        return candidate
    }

    var webLink: TerminalWebLink.Match? {
        guard case .web(let match) = kind else { return nil }
        return match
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
        let reported = start.flatMap { start in end.map { TerminalPreviewTapTarget.ordered(start, $0) } }
            .map { Span(start: $0.0, end: $0.1) }

        if let explicitTarget {
            if let url = TerminalExternalLink.url(selection: word, explicitTarget: explicitTarget) {
                return TerminalTapTarget(
                    kind: .web(TerminalWebLink.Match(printed: explicitTarget, url: url)),
                    text: explicitTarget,
                    span: reported
                )
            }
            return TerminalPreviewTapTarget.candidate(for: word, explicitTarget: explicitTarget).map {
                TerminalTapTarget(kind: .preview($0), text: word, span: reported)
            }
        }

        if let reported, let rows, columns > 0 {
            let grid = rows.map { TerminalPreviewTapTarget.cells(of: $0, columns: columns) }
            if let shift = TerminalPreviewTapTarget.rowShift(
                of: word, from: reported.start, to: reported.end, grid: grid
            ) {
                func shifted(_ cell: Cell, by rows: Int) -> Cell { Cell(row: cell.row + rows, column: cell.column) }
                let first = shifted(reported.start, by: shift)
                let last = shifted(reported.end, by: shift)
                // An address, which runs through characters a word stops at (`:`, `?`, `(`).
                // A local one previews through the server, as a printed `localhost:3000` does.
                if let located = TerminalWebLink.located(at: first, grid: grid) {
                    let local = TerminalPreviewLocalhostTarget(selection: located.match.printed) == nil
                        ? nil : TerminalPreviewCandidate(selection: located.match.printed)
                    return TerminalTapTarget(
                        kind: local.map(Kind.preview) ?? .web(located.match),
                        text: located.match.printed,
                        span: Span(start: shifted(located.start, by: -shift), end: shifted(located.end, by: -shift))
                    )
                }
                // A path, with the rows a program wrapped it onto.
                if let joined = TerminalPreviewTapTarget.hardWrappedSpan(word, from: first, to: last, grid: grid),
                   joined.text != word,
                   let candidate = TerminalPreviewTapTarget.candidate(for: joined.text) {
                    return TerminalTapTarget(
                        kind: .preview(candidate),
                        text: candidate.selectionText,
                        span: Span(start: shifted(joined.start, by: -shift), end: shifted(joined.end, by: -shift))
                    )
                }
            }
        }
        return TerminalPreviewTapTarget.candidate(for: word).map {
            TerminalTapTarget(kind: .preview($0), text: $0.selectionText, span: reported)
        }
    }
}

extension TerminalPreviewCandidate {
    /// The path or address as the preview names it, for copying.
    var selectionText: String {
        switch target {
        case .file(let path): path.value
        case .localhost(let target): target.url.absoluteString
        }
    }
}
