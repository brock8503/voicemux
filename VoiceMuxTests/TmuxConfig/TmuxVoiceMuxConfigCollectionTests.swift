import XCTest

@testable import VoiceMux

final class TmuxVoiceMuxConfigCollectionTests: XCTestCase {
    private let alias = ["@voicemux-alias-a": "label=a send=a", "@voicemux-alias-b": "label=b send=b"]

    private func parse(_ options: [String: String]) -> TmuxVoiceMuxConfig {
        TmuxVoiceMuxConfig.parse(alias.merging(options) { _, new in new })
    }

    private func codes(_ config: TmuxVoiceMuxConfig) -> Set<String> {
        Set(config.problems.map { "\($0.option) \($0.code.rawValue)" })
    }

    func testCollectionsInNameOrder() {
        let config = parse([
            "@voicemux-collection-zed": "title=Zed items=@b",
            "@voicemux-collection-claude": #"title="Claude tools" label=✳ items="@a @b""#,
        ])
        XCTAssertEqual(config.problems, [])
        XCTAssertEqual(config.collections, [
            TmuxCollection(id: "claude", title: "Claude tools", label: "✳", items: [
                .reference("a", label: nil), .reference("b", label: nil),
            ]),
            TmuxCollection(id: "zed", title: "Zed", label: nil, items: [.reference("b", label: nil)]),
        ])
    }

    func testTitleRequired() {
        let config = parse(["@voicemux-collection-c": "items=@a"])
        XCTAssertEqual(codes(config), ["@voicemux-collection-c missing-field"])
        XCTAssertEqual(config.collections, [])
    }

    func testItemsLimit() {
        let items = Array(repeating: "@a", count: 41).joined(separator: " ")
        let config = parse(["@voicemux-collection-c": "title=C items=\"\(items)\""])
        XCTAssertEqual(codes(config), ["@voicemux-collection-c too-many"])
        XCTAssertEqual(config.collections.first?.items.count, 40)
    }

    func testUnknownReferenceIsLeftOut() {
        let config = parse(["@voicemux-collection-c": #"title=C items="@a @nope - @b""#])
        XCTAssertEqual(codes(config), ["@voicemux-collection-c unknown-reference", "@voicemux-collection-c bad-grammar"])
        XCTAssertEqual(config.collections.first?.items, [.reference("a", label: nil), .reference("b", label: nil)])
    }

    func testMenuReferenceIsKept() {
        let config = parse([
            "@voicemux-menu-git": "label=git items=@a",
            "@voicemux-collection-c": #"title=C items="@git @a""#,
        ])
        XCTAssertEqual(config.problems, [])
        XCTAssertEqual(config.collections.first?.items, [.reference("git", label: nil), .reference("a", label: nil)])
    }

    /// A title is shown as plain text wherever it appears (palette tabs, Settings, a Duplicate copy): control
    /// characters go, a line break or tab reads as a space, and it is capped. It is still a valid collection.
    func testTitleIsShownWithoutControlCharactersAndCapped() {
        let config = parse([
            "@voicemux-collection-c": "title=\"Git\ttools\u{1B}[31m\nnow\" items=@a",
            "@voicemux-collection-d": "title=\"\(String(repeating: "x", count: 100))\" items=@a",
            "@voicemux-collection-e": "title=\"\u{07}\" items=@b",
        ])
        XCTAssertEqual(config.problems, [])
        XCTAssertEqual(config.collections.map(\.title), [
            "Git tools[31m now",
            String(repeating: "x", count: TmuxCollection.maxTitleCharacters),
            "e",
        ])
    }
}
