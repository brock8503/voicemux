import XCTest
@testable import VoiceMux

/// `scroll_terminal`'s arithmetic, its find and its arguments.
final class AgentScrollTests: XCTestCase {
    func testAPageKeepsTwoRowsOfTheLast() {
        XCTAssertEqual(AgentScroll.pageRows(paneRows: 40), 38)
        XCTAssertEqual(AgentScroll.pageRows(paneRows: 2), 1)
        XCTAssertEqual(AgentScroll.pageRows(paneRows: 0), 1)
    }

    /// A page is what the user sees, not the pane's tmux height: the tall grid is about twice the screen.
    func testShownRowsAreTheVisibleCellsNotTheGrid() {
        XCTAssertEqual(AgentScroll.shownRows(visibleHeight: 800, cellHeight: 20), 40)
        XCTAssertEqual(AgentScroll.shownRows(visibleHeight: 810, cellHeight: 20), 40)
        XCTAssertNil(AgentScroll.shownRows(visibleHeight: 800, cellHeight: 0))
        XCTAssertNil(AgentScroll.shownRows(visibleHeight: 0, cellHeight: 20))
    }

    func testUpDownAndBottom() {
        XCTAssertEqual(AgentScroll.target(from: 0, direction: .upward, pages: 2, pageRows: 38), 76)
        XCTAssertEqual(AgentScroll.target(from: 100, direction: .downward, pages: 1, pageRows: 38), 62)
        XCTAssertEqual(AgentScroll.target(from: 20, direction: .downward, pages: 1, pageRows: 38), 0)
        XCTAssertEqual(AgentScroll.target(from: 300, direction: .bottom, pages: 5, pageRows: 38), 0)
    }

    /// The newest match wins, case and accents ignored, and it lands about mid-page.
    func testFindTakesTheNewestMatchToMidPage() throws {
        let lines = (1...100).map { "line \($0)" } + ["Café ERROR here", "line 101", "error again"]
            + (1...30).map { "tail \($0)" }
        let found = try XCTUnwrap(AgentScroll.find("error", in: lines, pageRows: 20))
        XCTAssertEqual(found.line, "error again")
        XCTAssertEqual(found.rowsAboveBottom, 30 - 10)
        XCTAssertEqual(AgentScroll.find("cafe", in: lines, pageRows: 20)?.line, "Café ERROR here")
    }

    func testFindNearTheBottomStaysAtTheBottom() {
        XCTAssertEqual(AgentScroll.find("last", in: ["a", "b", "last"], pageRows: 20)?.rowsAboveBottom, 0)
    }

    func testFindWithNoMatchOrNoText() {
        XCTAssertNil(AgentScroll.find("nothing", in: ["a", "b"], pageRows: 20))
        XCTAssertNil(AgentScroll.find("  ", in: ["a", "b"], pageRows: 20))
    }

    func testArguments() throws {
        XCTAssertEqual(try AgentScroll.Request(AgentToolArguments(Data("{}".utf8))), AgentScroll.Request())
        XCTAssertEqual(
            try AgentScroll.Request(AgentToolArguments(Data(#"{"direction":"Down","pages":3,"pane":"%2"}"#.utf8))),
            AgentScroll.Request(direction: .downward, pages: 3, pane: "%2")
        )
        XCTAssertEqual(
            try AgentScroll.Request(AgentToolArguments(Data(#"{"find":"FAILED"}"#.utf8))).find, "FAILED"
        )
        XCTAssertThrowsError(try AgentScroll.Request(AgentToolArguments(Data(#"{"direction":"left"}"#.utf8))))
        XCTAssertThrowsError(try AgentScroll.Request(AgentToolArguments(Data(#"{"pages":21}"#.utf8))))
    }

    func testOutputSaysWhereTheViewIs() {
        let output = AgentScroll.Result(pane: "%0", rowsAboveBottom: 0, foundLine: nil).output.object
        XCTAssertEqual(output["at_bottom"], .bool(true))
        XCTAssertNil(output["found_line"])
        let found = AgentScroll.Result(pane: "%0", rowsAboveBottom: 12, foundLine: "x").output.object
        XCTAssertEqual(found["rows_above_bottom"], .number(12))
        XCTAssertEqual(found["found_line"], .string("x"))
    }
}
