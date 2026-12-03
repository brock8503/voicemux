import XCTest

@testable import VoiceMux

final class TmuxConfigGrammarTests: XCTestCase {
    func testBool() {
        for word in ["on", "yes", "true", "1"] { XCTAssertEqual(TmuxConfigGrammar.bool(word), true, word) }
        for word in ["off", "no", "false", "0"] { XCTAssertEqual(TmuxConfigGrammar.bool(word), false, word) }
        for word in ["maybe", "On", "TRUE", ""] { XCTAssertNil(TmuxConfigGrammar.bool(word), word) }
    }

    func testWords() throws {
        XCTAssertEqual(
            try TmuxConfigGrammar.words("esc=⎋ \"@a=two words\" ctrl"),
            ["esc=⎋", "@a=two words", "ctrl"])
    }

    func testWordsSplitOnTabAndNewline() throws {
        XCTAssertEqual(try TmuxConfigGrammar.words("  a\tb\nc  "), ["a", "b", "c"])
        XCTAssertEqual(try TmuxConfigGrammar.words(""), [])
    }

    func testQuotedPartOfWordAndEscapes() throws {
        XCTAssertEqual(try TmuxConfigGrammar.words(#"send="a \"b\" c\\" x"#), [#"send=a "b" c\"#, "x"])
        XCTAssertEqual(try TmuxConfigGrammar.words(#""a\nb" c\d"#), [#"a\nb"#, #"c\d"#])
        XCTAssertEqual(try TmuxConfigGrammar.words(#"""  x"#), ["", "x"])
    }

    func testUnterminatedQuote() {
        XCTAssertThrowsError(try TmuxConfigGrammar.words("\"open")) {
            XCTAssertEqual($0 as? TmuxConfigGrammarError, .unterminatedQuote)
        }
    }

    func testRecord() throws {
        XCTAssertEqual(
            try TmuxConfigGrammar.record("label=/c send=\"x y\""),
            ["label": "/c", "send": "x y"])
        XCTAssertEqual(try TmuxConfigGrammar.record("a=b=c"), ["a": "b=c"])
    }

    func testRecordErrors() {
        XCTAssertThrowsError(try TmuxConfigGrammar.record("label=a label=b")) {
            XCTAssertEqual($0 as? TmuxConfigGrammarError, .duplicateKey("label"))
        }
        XCTAssertThrowsError(try TmuxConfigGrammar.record("label=a stray")) {
            XCTAssertEqual($0 as? TmuxConfigGrammarError, .notKeyValue("stray"))
        }
        XCTAssertThrowsError(try TmuxConfigGrammar.record("=x")) {
            XCTAssertEqual($0 as? TmuxConfigGrammarError, .notKeyValue("=x"))
        }
        XCTAssertThrowsError(try TmuxConfigGrammar.record("a=\"x")) {
            XCTAssertEqual($0 as? TmuxConfigGrammarError, .unterminatedQuote)
        }
    }

    func testIsValidName() {
        XCTAssertTrue(TmuxConfigGrammar.isValidName("claude"))
        XCTAssertTrue(TmuxConfigGrammar.isValidName("a_b-1"))
        XCTAssertTrue(TmuxConfigGrammar.isValidName(String(repeating: "a", count: 32)))
        XCTAssertFalse(TmuxConfigGrammar.isValidName(String(repeating: "a", count: 33)))
        for bad in ["Claude", "", "-a", "_a", "a b", "é", "a\n"] {
            XCTAssertFalse(TmuxConfigGrammar.isValidName(bad), bad)
        }
    }

    func testProblemCodes() {
        XCTAssertEqual(TmuxConfigProblemCode.allCases.count, 13)
        XCTAssertEqual(TmuxConfigProblemCode.mixedMenuIcons.rawValue, "mixed-menu-icons")
        XCTAssertEqual(TmuxConfigProblemCode.unsafeFormat.rawValue, "unsafe-format")
    }
}
