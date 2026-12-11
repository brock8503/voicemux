import XCTest
@testable import VoiceMux

final class TmuxKeyTableTests: XCTestCase {
    // MARK: Key names

    func testControlLettersParseAndPrintCanonically() {
        XCTAssertEqual(TmuxKey(tmuxName: "C-a")?.description, "C-a")
        XCTAssertEqual(TmuxKey(tmuxName: "C-A"), TmuxKey(tmuxName: "C-a"))
        XCTAssertEqual(TmuxKey(tmuxName: "^A"), TmuxKey(tmuxName: "C-a"))
        XCTAssertEqual(TmuxKey(tmuxName: "c-b"), TmuxKey(tmuxName: "C-b"))
    }

    func testModifiersComeInOneOrderWhateverTheNameSays() {
        XCTAssertEqual(TmuxKey(tmuxName: "M-C-x"), TmuxKey(tmuxName: "C-M-x"))
        XCTAssertEqual(TmuxKey(tmuxName: "M-C-x")?.description, "C-M-x")
    }

    func testNamedKeysAndTheirAliases() {
        for name in ["Up", "Down", "Left", "Right", "Home", "End", "PPage", "NPage", "IC", "DC",
                     "F1", "F12", "Enter", "Tab", "BTab", "Escape", "BSpace", "Space"] {
            XCTAssertEqual(TmuxKey(tmuxName: name)?.description, name, name)
        }
        XCTAssertEqual(TmuxKey(tmuxName: "PgUp"), TmuxKey(tmuxName: "PPage"))
        XCTAssertEqual(TmuxKey(tmuxName: "PageDown"), TmuxKey(tmuxName: "NPage"))
        XCTAssertEqual(TmuxKey(tmuxName: "up"), TmuxKey(tmuxName: "Up"))
        XCTAssertEqual(TmuxKey(tmuxName: "S-Tab"), TmuxKey(tmuxName: "BTab"))
        XCTAssertEqual(TmuxKey(tmuxName: "C-m"), TmuxKey(tmuxName: "Enter"))
        XCTAssertEqual(TmuxKey(tmuxName: "C-i"), TmuxKey(tmuxName: "Tab"))
        XCTAssertEqual(TmuxKey(tmuxName: "C-["), TmuxKey(tmuxName: "Escape"))
        XCTAssertEqual(TmuxKey(tmuxName: "C-@"), TmuxKey(tmuxName: "C-Space"))
    }

    func testPunctuationIsItsOwnKey() {
        for name in ["\"", "%", "|", "\\", ";", "#", "~", "[", "{", "-", "'"] {
            XCTAssertEqual(TmuxKey(tmuxName: name)?.description, name, name)
        }
    }

    func testNamesTmuxHasButTheAppCantTypeAreNotKeys() {
        XCTAssertNil(TmuxKey(tmuxName: "None"))
        XCTAssertNil(TmuxKey(tmuxName: "MouseDown1Pane"))
        XCTAssertNil(TmuxKey(tmuxName: "WheelUpStatus"))
        XCTAssertNil(TmuxKey(tmuxName: ""))
    }

    func testTypedTextMapsToTheKeyItIs() {
        XCTAssertEqual(TmuxKey(inputText: "\u{1}"), TmuxKey(tmuxName: "C-a"))
        XCTAssertEqual(TmuxKey(inputText: "\u{2}"), TmuxKey(tmuxName: "C-b"))
        XCTAssertEqual(TmuxKey(inputText: "\u{0}"), TmuxKey(tmuxName: "C-Space"))
        XCTAssertEqual(TmuxKey(inputText: "\r"), TmuxKey(tmuxName: "Enter"))
        XCTAssertEqual(TmuxKey(inputText: "\t"), TmuxKey(tmuxName: "Tab"))
        XCTAssertEqual(TmuxKey(inputText: "\u{1B}"), TmuxKey(tmuxName: "Escape"))
        XCTAssertEqual(TmuxKey(inputText: "\u{7F}"), TmuxKey(tmuxName: "BSpace"))
        XCTAssertEqual(TmuxKey(inputText: " "), TmuxKey(tmuxName: "Space"))
        XCTAssertEqual(TmuxKey(inputText: "\u{1B}x"), TmuxKey(tmuxName: "M-x"))
        XCTAssertEqual(TmuxKey(inputText: "\u{1B}\u{1}"), TmuxKey(tmuxName: "C-M-a"))
        XCTAssertEqual(TmuxKey(inputText: "\u{1C}"), TmuxKey(tmuxName: "C-\\"))
        XCTAssertEqual(TmuxKey(inputText: "|"), TmuxKey(tmuxName: "|"))
        XCTAssertEqual(TmuxKey(inputText: "\""), TmuxKey(tmuxName: "\""))
        XCTAssertEqual(TmuxKey(inputText: "C"), TmuxKey(tmuxName: "C"))
        XCTAssertNotEqual(TmuxKey(inputText: "C"), TmuxKey(tmuxName: "c"))
    }

    func testTextThatIsNotOneKeyIsNoKey() {
        XCTAssertNil(TmuxKey(inputText: "ls"))
        XCTAssertNil(TmuxKey(inputText: ""))
        XCTAssertNil(TmuxKey(inputText: "\u{1B}[A"))
    }

    func testKeyEventsMapToTheirNamesWithTheirModifiers() {
        XCTAssertEqual(TmuxKey(keyEvent: GhosttySurfaceKeyEvent(keyCode: .arrowUp)), TmuxKey(tmuxName: "Up"))
        XCTAssertEqual(TmuxKey(keyEvent: GhosttySurfaceKeyEvent(keyCode: .f1)), TmuxKey(tmuxName: "F1"))
        XCTAssertEqual(TmuxKey(keyEvent: GhosttySurfaceKeyEvent(keyCode: .pageUp)), TmuxKey(tmuxName: "PPage"))
        XCTAssertEqual(
            TmuxKey(keyEvent: GhosttySurfaceKeyEvent(keyCode: .arrowLeft, mods: .ctrl)),
            TmuxKey(tmuxName: "C-Left")
        )
        XCTAssertEqual(
            TmuxKey(keyEvent: GhosttySurfaceKeyEvent(keyCode: .arrowRight, mods: [.alt, .shift])),
            TmuxKey(tmuxName: "M-S-Right")
        )
        XCTAssertEqual(TmuxKey(keyEvent: GhosttySurfaceKeyEvent(keyCode: .tab, mods: .shift)), TmuxKey(tmuxName: "BTab"))
        XCTAssertNil(TmuxKey(keyEvent: GhosttySurfaceKeyEvent(action: .release, keyCode: .arrowUp)))
    }

    func testAKeysInputIsTheBytesTheAppTypesForIt() {
        XCTAssertEqual(TmuxKey(tmuxName: "C-a")?.inputText, "\u{1}")
        XCTAssertEqual(TmuxKey(tmuxName: "C-Space")?.inputText, "\u{0}")
        XCTAssertEqual(TmuxKey(tmuxName: "M-x")?.inputText, "\u{1B}x")
        XCTAssertEqual(TmuxKey(tmuxName: "`")?.inputText, "`")
        XCTAssertEqual(TmuxKey(tmuxName: "Enter")?.inputText, "\r")
        XCTAssertNil(TmuxKey(tmuxName: "F12")?.inputText)
    }

    // MARK: list-keys

    func testListKeysLinesFromTmux34Parse() throws {
        let table = TmuxPrefixKeyTable.parse(
            prefix: "C-a\n",
            prefix2: "None\n",
            repeatTime: "500\n",
            listKeys: """
            bind-key    -T prefix       C-a                    send-prefix
            bind-key    -T prefix       \\"                     split-window
            bind-key    -T prefix       %                      split-window -h
            bind-key    -T prefix       |                      split-window -h -c "#{pane_current_path}"
            bind-key    -T prefix       c                      new-window
            bind-key    -T prefix       \\;                     last-pane
            bind-key    -T prefix       \\#                     list-buffers
            bind-key -r -T prefix       Up                     select-pane -U
            bind-key -r -T prefix       M-Up                   resize-pane -U 5
            bind-key    -T prefix       x                      confirm-before -p "kill-pane #P? (y/n)" kill-pane
            bind-key    -T prefix       r                      source-file /home/me/.tmux.conf \\; display-message "Reloaded"
            bind-key    -T prefix       MouseDown1Pane         select-pane
            """
        )

        XCTAssertEqual(table.prefixes, [try XCTUnwrap(TmuxKey(tmuxName: "C-a"))])
        XCTAssertEqual(table.repeatTime, 0.5)
        XCTAssertEqual(table.bindings.count, 11)
        XCTAssertEqual(table.skippedCount, 1)

        let quote = try XCTUnwrap(table.binding(for: XCTUnwrap(TmuxKey(tmuxName: "\""))))
        XCTAssertEqual(quote.commands, ["split-window"])
        XCTAssertFalse(quote.repeats)
        XCTAssertEqual(table.binding(for: try XCTUnwrap(TmuxKey(tmuxName: "|")))?.commands,
                       ["split-window -h -c \"#{pane_current_path}\""])
        XCTAssertEqual(table.binding(for: try XCTUnwrap(TmuxKey(tmuxName: ";")))?.commands, ["last-pane"])
        XCTAssertEqual(table.binding(for: try XCTUnwrap(TmuxKey(tmuxName: "#")))?.commands, ["list-buffers"])
        let up = try XCTUnwrap(table.binding(for: XCTUnwrap(TmuxKey(tmuxName: "Up"))))
        XCTAssertTrue(up.repeats)
        XCTAssertEqual(up.commands, ["select-pane -U"])
        XCTAssertEqual(table.binding(for: try XCTUnwrap(TmuxKey(tmuxName: "x")))?.commands,
                       ["confirm-before -p \"kill-pane #P? (y/n)\" kill-pane"])
        XCTAssertEqual(table.binding(for: try XCTUnwrap(TmuxKey(tmuxName: "r")))?.commands,
                       ["source-file /home/me/.tmux.conf", "display-message \"Reloaded\""])
    }

    func testTmux31QuotesItsPunctuationKeys() throws {
        let table = TmuxPrefixKeyTable.parse(
            prefix: "C-b", prefix2: "None", repeatTime: "500",
            listKeys: """
            bind-key -T prefix '"' split-window
            bind-key -T prefix "'" command-prompt -p index "select-window -t ':%%'"
            bind-key -T prefix '#' list-buffers
            """
        )
        XCTAssertEqual(table.binding(for: try XCTUnwrap(TmuxKey(tmuxName: "\"")))?.commands, ["split-window"])
        XCTAssertNotNil(table.binding(for: try XCTUnwrap(TmuxKey(tmuxName: "'"))))
        XCTAssertNotNil(table.binding(for: try XCTUnwrap(TmuxKey(tmuxName: "#"))))
    }

    func testASecondPrefixJoinsTheFirst() throws {
        let table = TmuxPrefixKeyTable.parse(prefix: "C-a", prefix2: "C-b", repeatTime: "600", listKeys: "")
        XCTAssertEqual(table.prefixes, [try XCTUnwrap(TmuxKey(tmuxName: "C-a")), try XCTUnwrap(TmuxKey(tmuxName: "C-b"))])
        XCTAssertEqual(table.repeatTime, 0.6)
    }

    func testNoPrefixAndABadRepeatTimeFallBack() {
        let table = TmuxPrefixKeyTable.parse(prefix: "None", prefix2: "None", repeatTime: "soon", listKeys: "")
        XCTAssertEqual(table.prefixes, [])
        XCTAssertEqual(table.repeatTime, 0.5)
    }

    func testLinesForOtherTablesAndJunkAreIgnored() {
        let table = TmuxPrefixKeyTable.parse(
            prefix: "C-b", prefix2: "None", repeatTime: "500",
            listKeys: """
            bind-key -T root C-Left select-pane -L
            not a binding
            bind-key -T prefix
            """
        )
        XCTAssertEqual(table.bindings.count, 0)
    }

    // MARK: Reading at attach

    @MainActor
    func testTheReaderAsksForThePrefixesRepeatTimeAndTableThenReportsIt() async throws {
        var asked: [String] = []
        let reader = TmuxKeyTableReader(run: { command in
            asked.append(command)
            switch command {
            case TmuxPrefixKeyTable.prefixCommand: return "C-a"
            case TmuxPrefixKeyTable.prefix2Command: return "None"
            case TmuxPrefixKeyTable.repeatTimeCommand: return "400"
            default: return "bind-key -T prefix | split-window -h"
            }
        })
        var reported: TmuxPrefixKeyTable?
        reader.onTable = { reported = $0 }
        await reader.read()

        XCTAssertEqual(asked, [
            "show-options -gv prefix", "show-options -gv prefix2", "show-options -gv repeat-time", "list-keys -T prefix",
        ])
        let table = try XCTUnwrap(reported)
        XCTAssertEqual(table.prefixes, [try XCTUnwrap(TmuxKey(tmuxName: "C-a"))])
        XCTAssertEqual(table.repeatTime, 0.4)
        XCTAssertEqual(table.bindings.count, 1)
    }

    @MainActor
    func testAFailedReadReportsNoTable() async {
        let reader = TmuxKeyTableReader(run: { _ in throw TmuxCommandError.commandFailed("no") })
        var reported = false
        reader.onTable = { _ in reported = true }
        await reader.read()
        XCTAssertFalse(reported)
    }
}

