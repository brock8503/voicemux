import XCTest
@testable import VoiceMux

/// How `TmuxEscapeHatchPolicy` splits a tmux command into words, and the exact problem it reports for each thing
/// tmux would read differently from those words.
final class TmuxEscapeHatchPolicyLexerTests: XCTestCase {
    private static let backslashEnd =
        "The tmux command ends in a backslash, which tmux reads as joining the next line. Remove it."
    private static let environment =
        "`$` before a name expands an environment variable when tmux reads the command, which the tmux "
            + "tool can't check. Put the text in single quotes to keep it literal."
    private static let home =
        "A `~` that starts a word expands to a home directory when tmux reads the command, which the tmux "
            + "tool can't check. Put it in single quotes to keep it literal."
    private static let semicolon =
        "An unquoted `;` starts another tmux command, and the tmux tool runs one command at a time. "
            + "Send each on its own."

    private func assertProblem(_ command: String, _ reason: String, line: UInt = #line) {
        XCTAssertEqual(TmuxEscapeHatchPolicy.check(command), .denied(reason: reason), command, line: line)
    }

    private func assertNoLexerProblem(_ command: String, line: UInt = #line) {
        XCTAssertEqual(TmuxEscapeHatchPolicy.check(command), .allowed, command, line: line)
    }

    func testABackslashAtTheEndIsRefused() {
        assertProblem(#"list-windows \"#, Self.backslashEnd)
    }

    func testABackslashBeforeALetterOrDigitIsRefused() {
        assertProblem(
            #"display-message \e"#,
            "`\\e` is a tmux escape the tmux tool can't check, so it can't run the command. Write the character itself."
        )
        assertProblem(
            #"display-message "\043""#,
            "`\\0` is a tmux escape the tmux tool can't check, so it can't run the command. Write the character itself."
        )
        assertNoLexerProblem(#"display-message \; \ x"#)
        assertNoLexerProblem(#"display-message '\e'"#)
    }

    func testADollarBeforeANameIsRefusedOutsideSingleQuotes() {
        for command in ["display-message $HOME", "display-message ${X}", "display-message $_x",
                        #"display-message "$HOME""#] {
            assertProblem(command, Self.environment)
        }
        assertNoLexerProblem("display-message '$HOME'")
        assertNoLexerProblem("display-message $ x")
        assertNoLexerProblem("display-message 5$")
    }

    func testATildeStartingAWordIsRefused() {
        for command in ["display-message ~/x", "display-message ~", #"display-message "~""#,
                        "display-message\t~"] {
            assertProblem(command, Self.home)
        }
        assertNoLexerProblem("display-message a~b")
        assertNoLexerProblem("display-message '~'")
    }

    func testAnUnquotedSemicolonIsRefused() {
        assertProblem("list-windows; kill-server", Self.semicolon)
        assertNoLexerProblem("display-message ';'")
        assertNoLexerProblem(#"display-message ";""#)
    }

    func testTheFirstProblemIsTheOneReported() {
        assertProblem("display-message $HOME ~ ;", Self.environment)
        assertProblem("display-message ~ $HOME", Self.home)
    }

    func testWordsSplitAsTmuxSplitsThem() {
        let cases: [(String, [String])] = [
            ("a\tb  c ", ["a", "b", "c"]),
            (#"'a'"b"c"#, ["abc"]),
            (#""a\"b""#, [#"a"b"#]),
            (#"'a\b'"#, [#"a\b"#]),
            (#""a\ b""#, ["a b"]),
            (#"\ x"#, [" x"]),
            (#"'' """#, ["", ""]),
            (#"a\"#, ["a"]),
            ("", [])
        ]
        for (command, words) in cases {
            XCTAssertEqual(TmuxEscapeHatchPolicy.words(command), words, command)
        }
    }
}
