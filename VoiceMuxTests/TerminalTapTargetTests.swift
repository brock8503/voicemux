import XCTest

@testable import VoiceMux

final class TerminalTapTargetTests: XCTestCase {
    private typealias Cell = TerminalPreviewTapTarget.Cell

    private func resolve(
        _ word: String, _ start: (Int, Int), _ end: (Int, Int), _ rows: [String], columns: Int = 20,
        explicitTarget: String? = nil
    ) -> TerminalTapTarget? {
        TerminalTapTarget.resolve(
            word: word, explicitTarget: explicitTarget,
            from: Cell(row: start.0, column: start.1), to: Cell(row: end.0, column: end.1),
            rows: rows, columns: columns
        )
    }

    private func span(_ start: (Int, Int), _ end: (Int, Int)) -> TerminalTapTarget.Span {
        TerminalTapTarget.Span(start: Cell(row: start.0, column: start.1), end: Cell(row: end.0, column: end.1))
    }

    private let inkRows = ["see VoiceMuxApp/Sour", "  ces/Preview/MenuPi", "  cker.swift now", "$ "]

    /// A wrapped path takes every row it is on, from its first cell to its last, whichever part was pressed.
    func testAWrappedPathTakesAllItsRows() {
        for (word, start, end) in [
            ("VoiceMuxApp/Sour", (0, 4), (0, 19)), ("ces/Preview/MenuPi", (1, 2), (1, 19)), ("cker.swift", (2, 2), (2, 11)),
        ] {
            let target = resolve(word, start, end, inkRows)
            XCTAssertEqual(target?.previewCandidate?.remotePath, "VoiceMuxApp/Sources/Preview/MenuPicker.swift", word)
            XCTAssertEqual(target?.text, "VoiceMuxApp/Sources/Preview/MenuPicker.swift", word)
            XCTAssertEqual(target?.span, span((0, 4), (2, 11)), word)
        }
    }

    /// A `~/` path Claude Code wrapped in a paragraph opens whole from either row, in the home directory: the
    /// second row's part alone (`s/window-agent-dot/mock.png`) once opened in the pane's current directory.
    func testAHomePathInkWrappedOpensWholeFromEitherRow() {
        let rows = ["  agent. The mock is at", "  ~/Development/scratch/voicemux-mock", "  s/window-agent-dot/mock.png.", ""]
        let whole = "~/Development/scratch/voicemux-mocks/window-agent-dot/mock.png"
        for (word, start, end) in [
            ("~/Development/scratch/voicemux-mock", (1, 2), (1, 36)), ("s/window-agent-dot/mock.png.", (2, 2), (2, 29)),
        ] {
            let target = resolve(word, start, end, rows, columns: 37)
            XCTAssertEqual(target?.previewCandidate?.path, .home("Development/scratch/voicemux-mocks/window-agent-dot/mock.png"), word)
            XCTAssertEqual(target?.text, whole, word)
            XCTAssertEqual(target?.segments.map(\.row), [1, 2], word)
            XCTAssertEqual(target?.segments.first?.columns, 2...36, word)
        }
    }

    /// The highlight covers each row's part, not the indent before the rows a program wrapped it onto.
    func testEachRowsPartLeavesOutTheIndent() {
        let segments = resolve("cker.swift", (2, 2), (2, 11), inkRows)?.segments
        XCTAssertEqual(segments, [
            TerminalTapTarget.Segment(row: 0, columns: 4...19),
            TerminalTapTarget.Segment(row: 1, columns: 2...19),
            TerminalTapTarget.Segment(row: 2, columns: 2...11),
        ])
        // A row off: the parts are in the selection's rows, the indents read from the text's.
        XCTAssertEqual(resolve("ces/Preview/MenuPi", (2, 2), (2, 19), inkRows)?.segments.map(\.columns), [4...19, 2...19, 2...11])
        XCTAssertEqual(resolve("docs/setup.md", (1, 0), (1, 12), ["$ ls", "docs/setup.md"])?.segments, [
            TerminalTapTarget.Segment(row: 1, columns: 0...12),
        ])
    }

    /// The span is in the rows the selection named, even when the text sits a row off them.
    func testTheSpanStaysInTheSelectionsRows() {
        let target = resolve("ces/Preview/MenuPi", (2, 2), (2, 19), inkRows)
        XCTAssertEqual(target?.span, span((1, 4), (3, 11)))
    }

    func testAPathOnOneRowTakesTheWordsCells() {
        let target = resolve("docs/setup.md", (1, 0), (1, 12), ["$ ls", "docs/setup.md", "$ "])
        XCTAssertEqual(target?.previewCandidate?.remotePath, "docs/setup.md")
        XCTAssertEqual(target?.span, span((1, 0), (1, 12)))
    }

    /// Ghostty's word stops at `:` and `?`; the address is found whole, wrapped by Ink, from any of its words.
    func testAWrappedAddressIsWholeFromAnyWord() {
        let rows = ["● Read: https://gith", "  ub.com/org/repo/pu", "  ll/42?tab=files ok", "$ "]
        for (word, start, end) in [("https", (0, 8), (0, 12)), ("ub.com/org/repo/pu", (1, 2), (1, 19)),
                                   ("tab=files", (2, 8), (2, 16))] {
            let target = resolve(word, start, end, rows)
            XCTAssertEqual(target?.webLink?.printed, "https://github.com/org/repo/pull/42?tab=files", word)
            XCTAssertEqual(target?.text, "https://github.com/org/repo/pull/42?tab=files", word)
            XCTAssertEqual(target?.span, span((0, 8), (2, 16)), word)
        }
    }

    func testALocalAddressPreviewsThroughTheServer() {
        let target = resolve("http://localhost:3000/a", (0, 4), (0, 26), ["at: http://localhost:3000/a"], columns: 40)
        XCTAssertEqual(target?.previewCandidate?.localhostTarget?.port, 3000)
    }

    func testAProgramsLinkKeepsItsDestination() {
        let web = resolve("the docs", (0, 0), (0, 7), ["the docs"], explicitTarget: "https://example.com/docs")
        XCTAssertEqual(web?.webLink?.url.absoluteString, "https://example.com/docs")
        let file = resolve("notes", (0, 0), (0, 4), ["notes"], explicitTarget: "file:///home/me/notes.txt")
        XCTAssertEqual(file?.previewCandidate?.remotePath, "/home/me/notes.txt")
    }

    func testPlainWordsAreNoTarget() {
        XCTAssertNil(resolve("hello", (0, 0), (0, 4), ["hello world"]))
        XCTAssertNil(resolve("v1.2", (0, 0), (0, 3), ["v1.2"]))
    }

    /// Without the screen's rows, a word still resolves on its own.
    func testAWordWithNoRowsResolvesAlone() {
        let target = TerminalTapTarget.resolve(word: "README.md", from: nil, to: nil, rows: nil, columns: 0)
        XCTAssertEqual(target?.previewCandidate?.remotePath, "README.md")
        XCTAssertNil(target?.span)
    }

    /// A `~/` path Claude Code wrapped inside a question's box opens whole from either row: the box's `│` border
    /// is the rows' indent, and the first row stops a column short of the box's edge (a user's screen, 37 columns).
    func testAPathWrappedInABoxOpensWholeFromEitherRow() {
        let rows = [
            "│ Reconnect resize (comparison above,",
            "│ ~/Development/scratch/voicemux-res",
            "│ ize-transitions/compare.png; videos",
            "│ in the same folder). Today a",
        ]
        let whole = "~/Development/scratch/voicemux-resize-transitions/compare.png"
        for (word, start, end) in [
            ("~/Development/scratch/voicemux-res", (1, 2), (1, 35)), ("ize-transitions/compare.png", (2, 2), (2, 28)),
        ] {
            let target = resolve(word, start, end, rows, columns: 37)
            XCTAssertEqual(target?.previewCandidate?.path, .home("Development/scratch/voicemux-resize-transitions/compare.png"), word)
            XCTAssertEqual(target?.text, whole, word)
            XCTAssertEqual(target?.segments, [
                TerminalTapTarget.Segment(row: 1, columns: 2...35),
                TerminalTapTarget.Segment(row: 2, columns: 2...28),
            ], word)
        }
    }

    /// A word a paragraph wrapped short of the edge isn't joined to a path starting the next row: the path opens
    /// alone, and a row ending a column short of the edge joins only what reads as one path.
    func testAWordBeforeAPathOnTheNextRowStaysApart() {
        let rows = ["│ The picture is saved under the", "│ ~/Pictures/mock.png file now.", "│ Last row of the box, full wid."]
        let target = resolve("~/Pictures/mock.png", (1, 2), (1, 20), rows, columns: 35)
        XCTAssertEqual(target?.previewCandidate?.path, .home("Pictures/mock.png"))
        XCTAssertEqual(resolve("the", (0, 28), (0, 30), rows, columns: 35)?.previewCandidate, nil)

        let list = ["│ docs/a/one.md", "│ docs/b/two.md", "│ and a row of prose to set the edge"]
        XCTAssertEqual(resolve("docs/a/one.md", (0, 2), (0, 14), list, columns: 37)?.previewCandidate?.remotePath, "docs/a/one.md")
        XCTAssertEqual(resolve("docs/b/two.md", (1, 2), (1, 14), list, columns: 37)?.previewCandidate?.remotePath, "docs/b/two.md")
    }

    private func segment(_ row: Int, _ columns: ClosedRange<Int>) -> TerminalTapTarget.Segment {
        TerminalTapTarget.Segment(row: row, columns: columns)
    }

    /// The press highlight is a frame for each segment: an address Ghostty joined over a soft wrap lights both rows.
    func testASoftWrappedAddressHighlightsBothRows() {
        let rows = ["● Read: https://gith", "ub.com/org ok", "$ "]
        let target = resolve("https://github.com/org", (0, 8), (1, 9), rows)
        XCTAssertEqual(target?.webLink?.printed, "https://github.com/org")
        XCTAssertEqual(target?.segments, [segment(0, 8...19), segment(1, 0...9)])
    }

    /// An address a program wrapped itself lights every row it is on, from whichever row was pressed.
    func testAnAddressAProgramWrappedHighlightsEveryRow() {
        let rows = ["● Read: https://gith", "  ub.com/org/repo/pu", "  ll/42?tab=files ok", "$ "]
        for (word, start, end) in [("https", (0, 8), (0, 12)), ("tab=files", (2, 8), (2, 16))] {
            XCTAssertEqual(
                resolve(word, start, end, rows)?.segments,
                [segment(0, 8...19), segment(1, 2...19), segment(2, 2...16)],
                word
            )
        }
    }

    /// An address wrapped inside a box, its first row a column short of the box's edge, opens whole and lights
    /// both rows, from either.
    func testAnAddressWrappedInABoxHighlightsEveryRow() {
        let rows = [
            "│ The guide for this lives at the",
            "│ https://example.com/voicemux/g",
            "│ uides/previews?tab=2 for now.",
        ]
        for (word, start, end) in [("https", (1, 2), (1, 6)), ("uides/previews", (2, 2), (2, 15))] {
            let target = resolve(word, start, end, rows, columns: 34)
            XCTAssertEqual(target?.webLink?.printed, "https://example.com/voicemux/guides/previews?tab=2", word)
            XCTAssertEqual(target?.segments, [segment(1, 2...31), segment(2, 2...21)], word)
        }
        // A word after an address that ends a row short of the box's edge isn't part of it.
        let apart = ["│ The guide for this lives at the", "│ https://example.com/voicemux/a", "│ and is short."]
        XCTAssertEqual(resolve("https", (1, 2), (1, 6), apart, columns: 34)?.webLink?.printed, "https://example.com/voicemux/a")
    }
}
