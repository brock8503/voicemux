import XCTest
@testable import VoiceMux

/// `@voicemux-words` and its file, read as the plugin's `check_words` reads them.
final class TmuxWordListTests: XCTestCase {
    func testSplitsAtSpacesTabsNewlinesAndCommas() {
        let reading = TmuxWordList.read("argocd, kustomize,Grafana\tzellij\n--frozen ,, ")
        XCTAssertEqual(reading.words, ["argocd", "kustomize", "Grafana", "zellij", "--frozen"])
        XCTAssertEqual(reading.problems, [])
    }

    func testARefusedWordIsDroppedAndTheRestKept() {
        let long = String(repeating: "a", count: 65)
        let reading = TmuxWordList.read("one tw\u{1}o \(long) three \(String(repeating: "é", count: 64))")
        XCTAssertEqual(reading.words, ["one", "three", String(repeating: "é", count: 64)])
        XCTAssertEqual(reading.problems.map(\.code), [.badGrammar, .tooLong])
    }

    func testWordsPastFiveHundredAreIgnored() {
        let text = (0...500).map { "w\($0)" }.joined(separator: " ")
        let reading = TmuxWordList.read(text)
        XCTAssertEqual(reading.words.count, 500)
        XCTAssertEqual(reading.words.last, "w499")
        XCTAssertEqual(reading.problems.map(\.code), [.tooMany])
    }

    func testThePathIsCheckedAndHomeIsWhereSFTPStarts() {
        XCTAssertNil(TmuxWordList.pathProblem("~/.config/voicemux/words.txt"))
        XCTAssertEqual(TmuxWordList.pathProblem("")?.code, .missingField)
        XCTAssertEqual(TmuxWordList.pathProblem("~/a\nb")?.code, .badGrammar)
        XCTAssertEqual(TmuxWordList.pathProblem(String(repeating: "a", count: 1025))?.code, .tooLong)
        XCTAssertEqual(TmuxWordList.sftpPath("~/.config/words.txt"), ".config/words.txt")
        XCTAssertEqual(TmuxWordList.sftpPath("/etc/words"), "/etc/words")
        XCTAssertEqual(TmuxWordList.sftpPath("words"), "words")
    }

    func testTheConfigKeepsTheWordsAndTheFile() {
        let config = TmuxVoiceMuxConfig.parse([
            "@voicemux-words": "argocd ok\u{1}x zellij",
            "@voicemux-words-file": "~/words.txt",
        ])
        XCTAssertEqual(config.words, ["argocd", "zellij"])
        XCTAssertEqual(config.wordsFile, "~/words.txt")
        XCTAssertEqual(config.problems.map(\.option), ["@voicemux-words"])
        XCTAssertTrue(config.hasOptions)
    }

    func testAValueOverTheByteLimitIsRefusedWhole() {
        let config = TmuxVoiceMuxConfig.parse(["@voicemux-words": String(repeating: "word ", count: 900)])
        XCTAssertEqual(config.words, [])
        XCTAssertEqual(config.problems.map(\.code), [.tooLong])
    }
}
