import XCTest
@testable import VoiceMux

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
            "DC": .delete, "Delete": .delete, "IC": .insert, "Insert": .insert,
            "F1": .function(1), "F12": .function(12), "f5": .function(5),
        ]
        for (name, base) in expected {
            XCTAssertEqual(try AgentKeyParser.parse(name), key(base), name)
        }
    }

    func testRejectsUnknownKeyWithMessage() {
        for name in ["Foo", "", "C-", "ab", "\n", "F0", "F13", "F+5", "Fx"] {
            XCTAssertThrowsError(try AgentKeyParser.parse(name), name) { error in
                XCTAssertTrue(error is AgentToolArgumentError, name)
                XCTAssertTrue(error.localizedDescription.contains("keys"), error.localizedDescription)
                XCTAssertTrue(error.localizedDescription.contains("Enter"), error.localizedDescription)
            }
        }
        XCTAssertThrowsError(try AgentKeyParser.parse("Foo")) {
            XCTAssertEqual(
                $0.localizedDescription,
                "Unknown key Foo in keys; nothing was sent. "
                    + "Use tmux key names such as Enter, Escape, Tab, Up, C-c, or a single character."
            )
        }
    }
}
