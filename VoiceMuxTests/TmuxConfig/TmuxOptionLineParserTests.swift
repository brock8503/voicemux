import XCTest

@testable import VoiceMux

final class TmuxOptionLineParserTests: XCTestCase {
    private func parse(_ reply: String) -> [String: String] {
        TmuxOptionLineParser.voiceMuxOptions(fromShowOptionsReply: reply)
    }

    func testKeepsOnlyVoiceMuxOptions() {
        let reply = """
            status-left "[#S] "
            @agent_active 1
            @voicemux-theme dracula
            @voicemux-zoom-owner x
            history-limit 50000
            mouse on
            """
        XCTAssertEqual(parse(reply), ["@voicemux-theme": "dracula"])
    }

    func testSkipsReservedNamesButKeepsSchema() {
        let reply = """
            @voicemux-zoom-choice a
            @voicemux-state-main 1
            @voicemux-rev 7
            @voicemux-schema 1
            """
        XCTAssertEqual(parse(reply), ["@voicemux-schema": "1"])
    }

    func testUnescapesQuotedValue() {
        let reply = #"@voicemux-x "tab\tand 'q' \$HOME #{pane_id}""#
        XCTAssertEqual(parse(reply), ["@voicemux-x": "tab\tand 'q' $HOME #{pane_id}"])
    }

    func testUnescapesEmbeddedQuote() {
        let reply = #"@voicemux-alias-a "label=/c send=\"/compact{Enter}\"""#
        XCTAssertEqual(parse(reply), ["@voicemux-alias-a": #"label=/c send="/compact{Enter}""#])
    }

    func testUnescapesSingleQuotedValue() {
        XCTAssertEqual(parse("@voicemux-font 'JetBrains Mono'"), ["@voicemux-font": "JetBrains Mono"])
    }

    func testNonASCII() {
        XCTAssertEqual(parse(#"@voicemux-a "label=✦ think""#), ["@voicemux-a": "label=✦ think"])
    }

    func testKeepsNewlineEscape() {
        XCTAssertEqual(parse(#"@voicemux-a "x\ny""#), ["@voicemux-a": "x\ny"])
    }

    func testOctalAndBackslashEscapes() {
        XCTAssertEqual(parse(#"@voicemux-a "\033[0m\\x""#), ["@voicemux-a": "\u{1B}[0m\\x"])
        XCTAssertEqual(parse(#"@voicemux-a "caf\303\251""#), ["@voicemux-a": "café"])
        XCTAssertEqual(parse(#"@voicemux-a \~home"#), ["@voicemux-a": "~home"])
    }

    func testUnescapesExactlyOnce() {
        XCTAssertEqual(parse(#"@voicemux-a "\\n""#), ["@voicemux-a": "\\n"])
    }

    func testBareWordAndEmptyValue() {
        XCTAssertEqual(parse("@voicemux-a plain\n@voicemux-b"), ["@voicemux-a": "plain", "@voicemux-b": ""])
    }
}
