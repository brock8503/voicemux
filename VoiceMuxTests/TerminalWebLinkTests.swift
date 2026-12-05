import XCTest

@testable import VoiceMux

final class TerminalWebLinkTests: XCTestCase {
    private typealias Cell = TerminalPreviewTapTarget.Cell

    private func url(_ rows: [String], _ row: Int, _ column: Int, columns: Int = 20) -> String? {
        TerminalWebLink.match(at: Cell(row: row, column: column), rows: rows, columns: columns)?.printed
    }

    func testAURLOnOneRow() {
        let rows = ["see https://example.com/a?b=1&c=2 now"]
        XCTAssertEqual(url(rows, 0, 10, columns: 40), "https://example.com/a?b=1&c=2")
        XCTAssertEqual(url(rows, 0, 4, columns: 40), "https://example.com/a?b=1&c=2", "the scheme")
        XCTAssertNil(url(rows, 0, 1, columns: 40), "the word before it")
        XCTAssertNil(url(rows, 0, 35, columns: 40), "the word after it")
    }

    /// The terminal wrapped it: each row is full and the next starts at column 0.
    func testASoftWrappedURLIsWholeFromEveryRow() {
        let rows = ["go https://example.c", "om/docs/install?v=2", "$ "]
        for (row, column) in [(0, 5), (1, 0), (1, 18)] {
            XCTAssertEqual(url(rows, row, column), "https://example.com/docs/install?v=2", "\(row),\(column)")
        }
    }

    /// The program wrapped it, as Ink does: full rows, the rows after indented.
    func testAHardWrappedURLIsWholeFromEveryRow() {
        let rows = ["● Read: https://gith", "  ub.com/org/repo/pu", "  ll/42 (merged)", "$ "]
        let whole = "https://github.com/org/repo/pull/42"
        for (row, column) in [(0, 9), (1, 2), (1, 19), (2, 3)] {
            XCTAssertEqual(url(rows, row, column), whole, "\(row),\(column)")
        }
        XCTAssertNil(url(rows, 2, 10), "the word after it")
    }

    func testTrailingPunctuationIsTrimmed() {
        for (printed, expected) in [
            ("https://example.com/a.", "https://example.com/a"),
            ("https://example.com/a,", "https://example.com/a"),
            ("https://example.com/a?!", "https://example.com/a"),
            ("'https://example.com/a'", "https://example.com/a"),
            ("https://example.com/a:", "https://example.com/a"),
        ] {
            XCTAssertEqual(url([printed + " x"], 0, 3, columns: 60), expected, printed)
        }
    }

    func testUnbalancedClosingBracketsAreTrimmedAndBalancedOnesKept() {
        XCTAssertEqual(url(["(see https://example.com/a)."], 0, 8, columns: 40), "https://example.com/a")
        XCTAssertEqual(
            url(["https://en.wikipedia.org/wiki/Foo_(bar) x"], 0, 3, columns: 60),
            "https://en.wikipedia.org/wiki/Foo_(bar)"
        )
        XCTAssertEqual(
            url(["[https://example.com/a]"], 0, 5, columns: 40),
            "https://example.com/a"
        )
        XCTAssertEqual(url(["https://example.com/a[0]"], 0, 5, columns: 40), "https://example.com/a[0]")
    }

    /// What is shown is what was printed; what loads is a URL, which may encode it.
    func testTheURLLoadsWhatWasPrinted() {
        let match = TerminalWebLink.match(at: Cell(row: 0, column: 3), rows: ["https://example.com/a[0]?q=1"], columns: 40)
        XCTAssertEqual(match?.printed, "https://example.com/a[0]?q=1")
        XCTAssertEqual(match?.url.host, "example.com")
        XCTAssertEqual(match?.url.query, "q=1")
        XCTAssertEqual(match?.url.path.removingPercentEncoding ?? match?.url.path, "/a[0]")
    }

    func testTheTappedOneOfTwoURLs() {
        let rows = ["http://a.test/x https://b.test/y"]
        XCTAssertEqual(url(rows, 0, 3, columns: 40), "http://a.test/x")
        XCTAssertEqual(url(rows, 0, 20, columns: 40), "https://b.test/y")
    }

    func testTextThatIsNoURLFindsNothing() {
        XCTAssertNil(url(["https:// and more"], 0, 2, columns: 40), "no host")
        XCTAssertNil(url(["ftp://example.com/a"], 0, 3, columns: 40), "not the web")
        XCTAssertNil(url(["see docs/setup.md"], 0, 6, columns: 40))
        XCTAssertNil(url([""], 0, 3), "an empty row")
        XCTAssertNil(url(["x"], 4, 0), "a row off the screen")
    }

    /// A row that ends in a URL and a next row that is something else stay apart.
    func testARowThatIsNotFullDoesNotJoin() {
        let rows = ["https://a.test/x", "  ignored"]
        XCTAssertEqual(url(rows, 0, 3), "https://a.test/x")
        XCTAssertNil(url(rows, 1, 3))
    }
}
