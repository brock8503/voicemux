import XCTest
@testable import VoiceMux

/// `list_links` finds what a tap would open, newest first, and `open_link` picks one by number or text.
final class AgentLinksTests: XCTestCase {
    private let output = """
    $ npm run dev
      Local:   http://localhost:5173/
    see https://github.com/example/repo/pull/12.
    wrote ./build/report.html and /tmp/out.log (done)
    docs at (https://docs.example.com/guide?tab=a&b=2), not 12:30 or a:b
    $ open https://github.com/example/repo/pull/12
    """

    func testLinksAreNewestFirstEachOnceAndKinded() {
        let links = AgentLinks.links(in: output)
        XCTAssertEqual(links.map(\.text), [
            "https://github.com/example/repo/pull/12",
            "https://docs.example.com/guide?tab=a&b=2",
            "/tmp/out.log",
            "./build/report.html",
            "http://localhost:5173/"
        ])
        XCTAssertEqual(links.map(\.number), [1, 2, 3, 4, 5])
        XCTAssertEqual(links.map(\.kind), [.web, .web, .file, .file, .local])
        XCTAssertEqual(links[0].candidate.webLink?.url.host, "github.com")
        XCTAssertNotNil(links[4].candidate.localhostTarget)
        XCTAssertEqual(links[2].candidate.path, .absolute("/tmp/out.log"))
    }

    func testABareLocalAddressIsALocalLink() {
        let links = AgentLinks.links(in: "  ➜  Network: localhost:3000")
        XCTAssertEqual(links.map(\.text), ["localhost:3000"])
        XCTAssertEqual(links.first?.kind, .local)
    }

    func testAtMostTwentyLinks() {
        let many = (1...30).map { "https://example.com/\($0)" }.joined(separator: "\n")
        let links = AgentLinks.links(in: many)
        XCTAssertEqual(links.count, AgentLinks.maxLinks)
        XCTAssertEqual(links.first?.text, "https://example.com/30")
    }

    func testPickingALink() throws {
        let links = AgentLinks.links(in: output)
        XCTAssertEqual(AgentLinks.pick(nil, from: links), .link(links[0]))
        XCTAssertEqual(AgentLinks.pick("  ", from: links), .link(links[0]))
        XCTAssertEqual(AgentLinks.pick("2", from: links), .link(links[1]))
        XCTAssertEqual(AgentLinks.pick("#3", from: links), .link(links[2]))
        XCTAssertEqual(AgentLinks.pick("DOCS", from: links), .link(links[1]))
        XCTAssertEqual(AgentLinks.pick("example", from: links), .ambiguous([links[0], links[1]]))
        XCTAssertEqual(AgentLinks.pick("9", from: links), .notFound)
        // A number no link has is read as text: the port finds the local address.
        let local = try XCTUnwrap(links.first { $0.text.contains("localhost") })
        XCTAssertEqual(AgentLinks.pick("5173", from: links), .link(local))
        XCTAssertEqual(AgentLinks.pick("gitlab", from: links), .notFound)
        XCTAssertEqual(AgentLinks.pick(nil, from: []), .notFound)
    }

    func testALinkNumberCanComeAsANumberOrText() throws {
        XCTAssertEqual(try AgentLinks.spec(AgentToolArguments(Data(#"{"link":2}"#.utf8))), "2")
        XCTAssertEqual(try AgentLinks.spec(AgentToolArguments(Data(#"{"link":"docs"}"#.utf8))), "docs")
        XCTAssertNil(try AgentLinks.spec(AgentToolArguments(Data("{}".utf8))))
    }

    func testFailuresTellTheAgentWhatToDo() {
        let links = AgentLinks.links(in: output)
        let ambiguous = AgentLinks.failure(for: .ambiguous([links[0], links[1]]), spec: "example")
        XCTAssertTrue(ambiguous.localizedDescription.contains("1. https://github.com"), ambiguous.localizedDescription)
        XCTAssertTrue(ambiguous.localizedDescription.contains("Ask the user which"))
        XCTAssertTrue(AgentLinks.failure(for: .notFound, spec: nil).localizedDescription.contains("No links"))
        XCTAssertTrue(AgentLinks.failure(for: .notFound, spec: "x").localizedDescription.contains("list_links"))
    }

    func testTheCatalogHasBothTools() {
        let names = VoiceMuxToolCatalog.all(fullControl: false).map(\.name)
        XCTAssertTrue(names.contains(AgentLinks.listName))
        XCTAssertTrue(names.contains(AgentLinks.openName))
    }
}
