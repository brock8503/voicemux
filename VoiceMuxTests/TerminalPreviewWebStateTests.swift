import XCTest

@testable import VoiceMux

/// The preview drawer keeps one web state across previews: a second link starts with no title or address, not the
/// first page's while its own page loads.
@MainActor
final class TerminalPreviewWebStateTests: XCTestCase {
    func testAnotherLinkStartsWithNoTitleOrAddress() throws {
        let first = try XCTUnwrap(TerminalPreviewCandidate(selection: "http://localhost:8765/"))
        let second = try XCTUnwrap(TerminalPreviewCandidate(selection: "http://localhost:3000/docs"))
        let state = TerminalPreviewWebState()

        state.show(first)
        state.title = "First page"
        state.url = URL(string: "http://localhost:8765/index.html")
        XCTAssertEqual(state.title(of: first), "First page")

        // Before the drawer has told the state (the view's change handler runs after the render), the first page's
        // title is still not the second's.
        XCTAssertNil(state.title(of: second))
        XCTAssertNil(state.url(of: second))

        state.show(second)
        XCTAssertNil(state.title)
        XCTAssertNil(state.url)
        XCTAssertNil(state.title(of: second))

        state.title = "Docs"
        state.show(second)
        XCTAssertEqual(state.title(of: second), "Docs", "the same link keeps its page's title")
    }
}
