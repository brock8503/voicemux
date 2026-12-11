import XCTest

@testable import VoiceMux

/// How `TmuxVoiceMuxConfig.parse` walks its options beyond what the shared vectors reach: which names count as
/// defined for references, the order families are read in, and the value-size check on families and words.
final class TmuxVoiceMuxConfigParseOrderTests: XCTestCase {
    private static let overlong = String(repeating: "a", count: TmuxVoiceMuxConfig.maxValueBytes + 1)

    private func codes(_ config: TmuxVoiceMuxConfig) -> [String] {
        config.problems.map { "\($0.option) \($0.code.rawValue)" }
    }

    func testAnOverlongFamilyValueIsRefusedOnceAndDropped() {
        let config = TmuxVoiceMuxConfig.parse([
            "@voicemux-alias-x": "label=x send=" + Self.overlong,
            "@voicemux-toolbar-default": "esc " + Self.overlong
        ])
        XCTAssertEqual(codes(config), ["@voicemux-alias-x too-long", "@voicemux-toolbar-default too-long"])
        XCTAssertEqual(config.aliases, [:])
        XCTAssertEqual(config.toolbars, [:])
    }

    func testOverlongWordsAreRefusedWhole() {
        let config = TmuxVoiceMuxConfig.parse(["@voicemux-words": "kubectl " + Self.overlong])
        XCTAssertEqual(codes(config), ["@voicemux-words too-long"])
        XCTAssertEqual(config.words, [])
    }

    /// A collection's name sorts before a menu's, but menus are read first, so a collection can hold one.
    func testACollectionHoldsAMenuReadAfterItsName() {
        let config = TmuxVoiceMuxConfig.parse([
            "@voicemux-alias-a": "label=a send=a",
            "@voicemux-menu-m": "label=m items=@a",
            "@voicemux-collection-c": "title=C items=@m"
        ])
        XCTAssertEqual(codes(config), [])
        XCTAssertEqual(config.collections.map(\.items), [[.reference("m", label: nil)]])
    }

    /// A refused alias within the limit is still defined: a list naming it has no unknown reference.
    func testARefusedAliasIsStillDefinedForReferences() {
        let config = TmuxVoiceMuxConfig.parse([
            "@voicemux-alias-bad": "label=bad",
            "@voicemux-toolbar-default": "esc @bad"
        ])
        XCTAssertEqual(codes(config), ["@voicemux-alias-bad missing-field"])
        XCTAssertNotNil(config.toolbars["default"])
    }

    /// An alias past the limit isn't defined: a list naming it refers to nothing.
    func testAnAliasPastTheLimitIsNotDefined() {
        var options = ["@voicemux-toolbar-default": "esc @z"]
        for index in 0..<200 { options["@voicemux-alias-a\(index)"] = "label=a send=a" }
        options["@voicemux-alias-z"] = "label=z send=z"
        let config = TmuxVoiceMuxConfig.parse(options)
        XCTAssertEqual(codes(config), [
            "@voicemux-alias-z too-many", "@voicemux-toolbar-default unknown-reference"
        ])
    }

    /// Reserved and state options are skipped without a problem; other names are unknown.
    func testReservedOptionsAreSkipped() {
        let config = TmuxVoiceMuxConfig.parse([
            "@voicemux-rev": "3", "@voicemux-state-pane": "x", "@voicemux-zoom-owner": "1", "@voicemux-nope": "1"
        ])
        XCTAssertEqual(codes(config), ["@voicemux-nope unknown-option"])
    }
}
