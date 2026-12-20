import XCTest

@testable import VoiceMux

/// A path the terminal wrapped (Ghostty joins a soft wrap, so the word it finds spans the rows) opens whole, with
/// every row it is on lit, whichever row the press was on.
final class TerminalSoftWrappedPathTapTests: XCTestCase {
    private typealias Cell = TerminalPreviewTapTarget.Cell

    func testAPathTheTerminalWrappedOpensWholeOverItsRows() {
        let path = "/home/demo/projects/voicemux/VoiceMuxApp/Sources/Preview/Components/Sheets/Drawer/"
            + "TerminalPreviewWrappedPathFixture.swift"
        let columns = 50
        let rows = stride(from: 0, to: path.count, by: columns).map { offset -> String in
            let start = path.index(path.startIndex, offsetBy: offset)
            return String(path[start..<path.index(start, offsetBy: min(columns, path.count - offset))])
        } + ["$ "]
        XCTAssertEqual(rows.count, 4)
        let end = Cell(row: 2, column: path.count - 2 * columns - 1)

        let target = TerminalTapTarget.resolve(
            word: path, from: Cell(row: 0, column: 0), to: end, rows: rows, columns: columns
        )

        XCTAssertEqual(target?.previewCandidate?.remotePath, path)
        XCTAssertEqual(target?.segments.map(\.row), [0, 1, 2])
        XCTAssertEqual(target?.segments.last?.columns, 0...end.column)
    }
}
