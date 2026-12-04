import XCTest

@testable import VoiceMux

final class TmuxKeyTokensTests: XCTestCase {
    func testTextThenEnter() throws {
        XCTAssertEqual(try TmuxKeyTokens.parse("/compact{Enter}"), [.text("/compact"), .key(.enter, [])])
    }

    func testControlCharacter() throws {
        XCTAssertEqual(try TmuxKeyTokens.parse("{C-c}"), [.control("c")])
        XCTAssertEqual(try TmuxKeyTokens.parse("{C-[}"), [.control("[")])
        XCTAssertEqual(try TmuxKeyTokens.parse("{C-Space}"), [.control(" ")])
    }

    func testDoubledBracesAreLiteralAndMergeWithText() throws {
        XCTAssertEqual(try TmuxKeyTokens.parse("{{x}}"), [.text("{x}")])
        XCTAssertEqual(try TmuxKeyTokens.parse("a{Space}b{{"), [.text("a b{")])
        XCTAssertEqual(try TmuxKeyTokens.parse(""), [])
    }

    func testKeyNames() throws {
        let keys: [(String, AliasStep)] = [
            ("Enter", .key(.enter, [])),
            ("Esc", .key(.escape, [])),
            ("Escape", .key(.escape, [])),
            ("Tab", .key(.tab, [])),
            ("BTab", .key(.tab, .shift)),
            ("BSpace", .key(.backspace, [])),
            ("DC", .key(.delete, [])),
            ("Up", .key(.arrowUp, [])),
            ("Down", .key(.arrowDown, [])),
            ("Left", .key(.arrowLeft, [])),
            ("Right", .key(.arrowRight, [])),
            ("Home", .key(.home, [])),
            ("End", .key(.end, [])),
            ("PgUp", .key(.pageUp, [])),
            ("PPage", .key(.pageUp, [])),
            ("PgDn", .key(.pageDown, [])),
            ("NPage", .key(.pageDown, [])),
            ("Space", .text(" ")),
        ]
        for (name, step) in keys {
            XCTAssertEqual(try TmuxKeyTokens.parse("{\(name)}"), [step], name)
        }
    }

    func testMetaAndShift() throws {
        XCTAssertEqual(try TmuxKeyTokens.parse("{M-x}"), [.text("\u{1B}x")])
        XCTAssertEqual(try TmuxKeyTokens.parse("{M-Space}"), [.text("\u{1B} ")])
        XCTAssertEqual(try TmuxKeyTokens.parse("{M-Left}"), [.key(.arrowLeft, .option)])
        XCTAssertEqual(try TmuxKeyTokens.parse("{S-Up}"), [.key(.arrowUp, .shift)])
        XCTAssertEqual(try TmuxKeyTokens.parse("{S-Space}"), [.text(" ")])
        XCTAssertEqual(try TmuxKeyTokens.parse("{S-Tab}"), [.key(.tab, .shift)])
    }

    func testUnknownTokens() {
        for token in ["Nope", "", "enter", "space", "C-Enter", "C-ab", "C-é", "M-ab", "S-x", "C-M-x", "C-", "M- "] {
            XCTAssertThrowsError(try TmuxKeyTokens.parse("a{\(token)}"), token) {
                XCTAssertEqual($0 as? TmuxKeyTokenError, .unknownToken(token), token)
            }
        }
    }

    func testLoneClosingBraceIsUnknown() {
        XCTAssertThrowsError(try TmuxKeyTokens.parse("a}b")) {
            XCTAssertEqual($0 as? TmuxKeyTokenError, .unknownToken("}"))
        }
    }

    func testOpenBraceWithoutAClose() {
        XCTAssertThrowsError(try TmuxKeyTokens.parse("x{Enter")) {
            XCTAssertEqual($0 as? TmuxKeyTokenError, .unterminated)
        }
    }

    func testInsertTextKeepsLineBreaksSpacesAndBracesAndSkipsOtherKeys() throws {
        XCTAssertEqual(try TmuxKeyTokens.insertText("ultrathink "), "ultrathink ")
        XCTAssertEqual(try TmuxKeyTokens.insertText("a{Enter}b{{c}}{Tab}{C-c}{M-x}{Space}d{S-Space}e"), "a\nb{c} d e")
        XCTAssertThrowsError(try TmuxKeyTokens.insertText("{Nope}")) {
            XCTAssertEqual($0 as? TmuxKeyTokenError, .unknownToken("Nope"))
        }
    }

    func testStepsRoundTripThroughCodable() throws {
        let steps: [AliasStep] = [.text("a"), .key(.tab, .shift), .control("c")]
        let data = try JSONEncoder().encode(steps)
        XCTAssertEqual(try JSONDecoder().decode([AliasStep].self, from: data), steps)
    }
}
