import XCTest

@testable import VoiceMux

/// The edges of reading keys and `list-keys` lines: Escape twice, keys of more than one scalar, the last control
/// characters, a binding's notes and combined flags, and how tmux's words read quotes and backslashes. Pins them
/// ahead of breaking up `TmuxKey(inputText:)`, `parseLine` and `TmuxLineTokens.tokens`.
final class TmuxKeyTableEdgeTests: XCTestCase {
    func testTypedTextAtTheEdges() {
        XCTAssertEqual(TmuxKey(inputText: "\u{1B}\u{1B}"), TmuxKey(tmuxName: "M-Escape"))
        XCTAssertNil(TmuxKey(inputText: "\u{1B}\u{1B}x"), "Meta twice is no key")
        XCTAssertEqual(TmuxKey(inputText: "\u{1F}"), TmuxKey(tmuxName: "C-_"))
        XCTAssertEqual(TmuxKey(inputText: "\u{1A}"), TmuxKey(tmuxName: "C-z"))
        XCTAssertEqual(TmuxKey(inputText: "\u{1B}\r"), TmuxKey(tmuxName: "M-Enter"))
        XCTAssertEqual(TmuxKey(inputText: "e\u{301}")?.description, "e\u{301}", "one character of two scalars")
        XCTAssertEqual(TmuxKey(inputText: "\u{1B}e\u{301}")?.description, "M-e\u{301}")
        XCTAssertNil(TmuxKey(inputText: "\u{1B}ab"))
    }

    func testABindingsNotesAndCombinedFlags() throws {
        let table = TmuxPrefixKeyTable.parse(
            prefix: "C-b", prefix2: "None", repeatTime: "500",
            listKeys: """
            bind-key -N "Split the pane" -T prefix s split-window
            bind-key -rT prefix Down select-pane -D
            bind-key -T prefix -N "Kill it" k kill-pane
            bind-key -T
            bind-key -T prefix -N
            bind -T prefix z resize-pane -Z
            bind-key -T prefix q \\;
            """
        )
        XCTAssertEqual(table.binding(for: try XCTUnwrap(TmuxKey(tmuxName: "s")))?.commands, ["split-window"])
        let down = try XCTUnwrap(table.binding(for: XCTUnwrap(TmuxKey(tmuxName: "Down"))))
        XCTAssertTrue(down.repeats)
        XCTAssertEqual(down.commands, ["select-pane -D"])
        XCTAssertEqual(table.binding(for: try XCTUnwrap(TmuxKey(tmuxName: "k")))?.commands, ["kill-pane"])
        XCTAssertEqual(table.binding(for: try XCTUnwrap(TmuxKey(tmuxName: "z")))?.commands, ["resize-pane -Z"])
        XCTAssertNil(table.binding(for: try XCTUnwrap(TmuxKey(tmuxName: "q"))), "a binding of no command")
        XCTAssertEqual(table.bindings.count, 4)
        XCTAssertEqual(table.skippedCount, 0)
    }

    func testTmuxsWords() {
        let line = #"  a\ b "c \" d" 'e \ f' "g'h" x\"#
        let tokens = TmuxLineTokens.tokens(line)
        XCTAssertEqual(tokens.map(\.value), ["a b", "c \" d", "e \\ f", "g'h", "x"])
        XCTAssertEqual(tokens.map { String($0.raw) }, [#"a\ b"#, #""c \" d""#, #"'e \ f'"#, #""g'h""#, #"x\"#])
        XCTAssertEqual(TmuxLineTokens.tokens(" \t ").count, 0)
        XCTAssertEqual(TmuxLineTokens.tokens("'open quote").map(\.value), ["open quote"])
    }
}
