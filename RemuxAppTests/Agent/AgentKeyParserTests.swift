import XCTest
@testable import Remux

final class AgentKeyParserTests: XCTestCase {
    private func key(_ base: AgentKey.Base, control: Bool = false, meta: Bool = false, shift: Bool = false) -> AgentKey {
        AgentKey(base: base, control: control, meta: meta, shift: shift)
    }

    func testParsesControlChord() throws {
        XCTAssertEqual(try AgentKeyParser.parse("C-c"), key(.character("c"), control: true))
        XCTAssertEqual(try AgentKeyParser.parse("^d"), key(.character("d"), control: true))
        XCTAssertEqual(try AgentKeyParser.parse("M-x"), key(.character("x"), meta: true))
        XCTAssertEqual(try AgentKeyParser.parse("C-M-Up"), key(.up, control: true, meta: true))
        XCTAssertEqual(try AgentKeyParser.parse("S-Tab"), key(.tab, shift: true))
        XCTAssertEqual(try AgentKeyParser.parse("C--"), key(.character("-"), control: true))
    }

    func testParsesNamedKeys() throws {
        let expected: [String: AgentKey.Base] = [
            "Enter": .enter, "Escape": .escape, "Tab": .tab, "BTab": .backTab, "BSpace": .backspace,
            "Up": .up, "Down": .down, "Left": .left, "Right": .right, "Home": .home, "End": .end,
            "PageUp": .pageUp, "PageDown": .pageDown, "PgUp": .pageUp, "PgDn": .pageDown,
            "PPage": .pageUp, "NPage": .pageDown, "enter": .enter, "Space": .character(" "),
            "a": .character("a"), "-": .character("-"), "/": .character("/"),
        ]
        for (name, base) in expected {
            XCTAssertEqual(try AgentKeyParser.parse(name), key(base), name)
        }
    }

    func testRejectsUnknownKeyWithMessage() {
        for name in ["Foo", "", "C-", "ab", "\n"] {
            XCTAssertThrowsError(try AgentKeyParser.parse(name), name) { error in
                XCTAssertTrue(error is AgentToolArgumentError, name)
                XCTAssertTrue(error.localizedDescription.contains("keys"), error.localizedDescription)
                XCTAssertTrue(error.localizedDescription.contains("Enter"), error.localizedDescription)
            }
        }
        XCTAssertThrowsError(try AgentKeyParser.parse("Foo")) {
            XCTAssertEqual($0.localizedDescription, "Unknown key Foo in keys. Use tmux key names such as Enter, Escape, Tab, Up, C-c, or a single character.")
        }
    }
}
