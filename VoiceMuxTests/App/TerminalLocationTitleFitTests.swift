import XCTest
@testable import VoiceMux

/// Widths are in characters here: every character, "…" included, measures 1.
final class TerminalLocationTitleFitTests: XCTestCase {
    private let measure: (String) -> CGFloat = { CGFloat($0.count) }

    private func fit(_ session: String, _ window: String?, _ pane: String?, width: CGFloat) -> TerminalLocationTitle.Fit {
        TerminalLocationTitle(session: session, window: window, pane: pane)
            .fit(in: width, separator: " › ", measure: measure)
    }

    func testShortenedNameKeepsItsFirstLetterAndEnd() {
        XCTAssertEqual(TerminalLocationTitle.shortened("voiceterm", to: 9), "voiceterm")
        XCTAssertEqual(TerminalLocationTitle.shortened("voiceterm", to: 8), "v…ceterm")
        XCTAssertEqual(TerminalLocationTitle.shortened("voiceterm", to: 4), "v…rm")
        XCTAssertEqual(TerminalLocationTitle.shortened("session", to: 4), "s…on")
    }

    func testShortestKeepsThreeOrSixLetters() {
        XCTAssertEqual(TerminalLocationTitle.shortest("session", keeping: 3), 4)
        XCTAssertEqual(TerminalLocationTitle.shortest("init", keeping: 3), 4)
        XCTAssertEqual(TerminalLocationTitle.shortest("abc", keeping: 3), 3)
        XCTAssertEqual(TerminalLocationTitle.shortest("claude-ui-polish", keeping: 6), 7)
    }

    func testEverythingFitsOnOneLineWhole() {
        // 4 + 3 + 9 + 3 + 16 = 35
        XCTAssertEqual(fit("init", "voiceterm", "claude-ui-polish", width: 35),
                       .oneLine(session: "init", window: "voiceterm", pane: "claude-ui-polish"))
    }

    func testSessionShortensBeforeWindow() {
        // 7 + 3 + 9 + 3 + 3 = 25
        XCTAssertEqual(fit("session", "voiceterm", "vim", width: 24),
                       .oneLine(session: "s…sion", window: "voiceterm", pane: "vim"))
        XCTAssertEqual(fit("session", "voiceterm", "vim", width: 23),
                       .oneLine(session: "s…ion", window: "voiceterm", pane: "vim"))
    }

    func testWindowShortensOnceSessionIsAtItsShortest() {
        // session "s…on" (4): 4 + 3 + window + 3 + 3 = 19 → window 6
        XCTAssertEqual(fit("session", "voiceterm", "vim", width: 19),
                       .oneLine(session: "s…on", window: "v…term", pane: "vim"))
    }

    func testPaneShortensLastThenTwoLines() {
        // "init" can't shrink; window at "v…rm" (4): 4 + 3 + 4 + 3 + pane = 22 → pane 8
        XCTAssertEqual(fit("init", "voiceterm", "claude-ui-polish", width: 22),
                       .oneLine(session: "init", window: "v…rm", pane: "c…polish"))
        // pane at "c…olish" (7) is 21 wide; one less goes to two lines
        XCTAssertEqual(fit("init", "voiceterm", "claude-ui-polish", width: 21),
                       .oneLine(session: "init", window: "v…rm", pane: "c…olish"))
        XCTAssertEqual(fit("init", "voiceterm", "claude-ui-polish", width: 20), .twoLines)
    }

    func testTitleWithoutPaneShortensSessionThenWindow() {
        XCTAssertEqual(fit("session", "voiceterm", nil, width: 13),
                       .oneLine(session: "s…on", window: "v…term", pane: nil))
        XCTAssertEqual(fit("session", "voiceterm", nil, width: 10), .twoLines)
    }
}
