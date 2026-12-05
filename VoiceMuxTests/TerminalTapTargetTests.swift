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
}
