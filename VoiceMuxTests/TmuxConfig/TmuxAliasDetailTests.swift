import XCTest

@testable import VoiceMux

/// The alias detail shows exactly what an alias sends: its text as written, and any character that wouldn't show
/// spelled out.
final class TmuxAliasDetailTests: XCTestCase {
    private func alias(_ sourceText: String, insert: Bool = false) -> TmuxAlias {
        TmuxAlias(
            name: "a", label: "a", symbol: nil, hint: nil,
            action: insert ? .insert(sourceText) : .send([.text(sourceText)]), sourceText: sourceText
        )
    }

    func testKeyTokensShowAsWritten() throws {
        let config = TmuxVoiceMuxConfig.parse(["@voicemux-alias-c": #"label=c send="/compact{Enter}{C-c}""#])
        let compact = try XCTUnwrap(config.aliases["c"])
        XCTAssertEqual(compact.visibleSourceText, "/compact{Enter}{C-c}")
        XCTAssertTrue(compact.sends)
        XCTAssertFalse(alias("x", insert: true).sends)
    }

    func testCharactersThatWouldNotShowAreSpelledOut() {
        XCTAssertEqual(alias("a\u{1B}b").visibleSourceText, "a<U+001B>b")
        XCTAssertEqual(alias("ok\u{202E}txt").visibleSourceText, "ok<U+202E>txt")
        XCTAssertEqual(alias("x\u{200B}y").visibleSourceText, "x<U+200B>y")
        XCTAssertEqual(alias("caf\u{E9} \u{2713}").visibleSourceText, "caf\u{E9} \u{2713}")
    }
}
