import XCTest

@testable import VoiceMux

/// The examples in `Fixtures/rest-links-vectors.json`, which the Ghostty fork's renderer passes too
/// (`src/remux/rest_links.zig` keeps a copy): what a tap on each cell opens must be the links the renderer colours.
final class RestLinksVectorTests: XCTestCase {
    private struct Vectors: Decodable {
        struct Case: Decodable {
            let name: String
            let cols: Int
            let rows: [String]
            let links: [String]
        }

        let cases: [Case]
    }

    /// Ghostty's default `selection-word-chars`: where the word a tap finds stops.
    private static let wordBoundaries = Set("\t '\"│`|:,()[]{}<>$")

    func testATapOpensExactlyTheLinksTheRendererColours() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "rest-links-vectors", withExtension: "json"))
        let vectors = try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
        XCTAssertGreaterThan(vectors.cases.count, 10)
        for vector in vectors.cases {
            var opened = Set<String>()
            for (row, text) in vector.rows.enumerated() {
                let cells = Array(text)
                for column in cells.indices {
                    let (word, start, end) = Self.word(in: cells, at: column)
                    let target = TerminalTapTarget.resolve(
                        word: word,
                        from: TerminalTapTarget.Cell(row: row, column: start),
                        to: TerminalTapTarget.Cell(row: row, column: end),
                        rows: vector.rows,
                        columns: vector.cols
                    )
                    if let target { opened.insert(target.text) }
                }
            }
            XCTAssertEqual(opened, Set(vector.links), vector.name)
        }
    }

    /// The word Ghostty selects at `column`: the run of characters around it up to a boundary, or the boundary
    /// character alone.
    private static func word(in cells: [Character], at column: Int) -> (String, Int, Int) {
        guard !wordBoundaries.contains(cells[column]) else { return (String(cells[column]), column, column) }
        var start = column
        while start > 0, !wordBoundaries.contains(cells[start - 1]) { start -= 1 }
        var end = column
        while end + 1 < cells.count, !wordBoundaries.contains(cells[end + 1]) { end += 1 }
        return (String(cells[start...end]), start, end)
    }
}
