@testable import VoiceMux
import XCTest

/// The draft can be edited while dictation runs. New words go in at the caret, wherever it is: moving it or
/// editing keeps everything heard so far as the user's own text, and the recogniser changes only the words it has
/// added since.
@MainActor
final class ComposerDictationSpotTests: XCTestCase {
    private func spot(_ text: String, caret: Int? = nil) -> GhosttyComposerDictationSpot {
        GhosttyComposerDictationSpot(
            text: text,
            caret: NSRange(location: caret ?? text.utf16.count, length: 0)
        )
    }

    private func edit(
        _ spot: inout GhosttyComposerDictationSpot, to text: String, at location: Int, replacing length: Int = 0
    ) {
        spot.edit(NSRange(location: location, length: length), replacement: text)
    }

    private func moveCaret(_ spot: inout GhosttyComposerDictationSpot, to location: Int) {
        spot.selectionChanged(to: NSRange(location: location, length: 0))
    }

    func testHeardWordsFollowTheDraftWithASpace() {
        var spot = spot("git")
        spot.hear("status")
        XCTAssertEqual(spot.text, "git status")
        spot.hear("status please")
        XCTAssertEqual(spot.text, "git status please")
        XCTAssertEqual(spot.range, NSRange(location: 3, length: 14))
        XCTAssertEqual(spot.caret, NSRange(location: 17, length: 0))
    }

    func testAnEmptyDraftTakesTheWordsAsTheyAre() {
        var spot = spot("")
        spot.hear("hello there")
        XCTAssertEqual(spot.text, "hello there")
    }

    func testWordsGoWhereTheCaretIsWithSpacesEitherSide() {
        var spot = spot("ls -la", caret: 2)
        spot.hear("files")
        XCTAssertEqual(spot.text, "ls files -la")
        XCTAssertEqual(spot.caret, NSRange(location: 8, length: 0))
    }

    func testTypingAfterTheWordsKeepsThemAndNewWordsFollowTheTyping() {
        var spot = spot("echo")
        spot.hear("one")
        edit(&spot, to: " x", at: spot.text.utf16.count)
        XCTAssertEqual(spot.text, "echo one x")
        spot.hear("one two")
        XCTAssertEqual(spot.text, "echo one x two")
    }

    func testMovingTheCaretSendsNewWordsThere() {
        var spot = spot("cat")
        spot.hear("file")
        moveCaret(&spot, to: 0)
        spot.hear("file name")
        XCTAssertEqual(spot.text, "name cat file")
    }

    func testTheCaretTheWordsLeaveChangesNothing() {
        var spot = spot("")
        spot.hear("a")
        spot.selectionChanged(to: spot.caret)
        spot.hear("a b")
        XCTAssertEqual(spot.text, "a b")
    }

    func testTypingEarlierInTheDraftTakesTheWordsThere() {
        var spot = spot("cat")
        spot.hear("file")
        edit(&spot, to: "s", at: 0)
        spot.hear("file name")
        XCTAssertEqual(spot.text, "s name cat file")
    }

    func testTypingIntoAnEmptyDraftGoesBeforeTheWords() {
        var spot = spot("")
        edit(&spot, to: "git ", at: 0)
        spot.hear("status")
        XCTAssertEqual(spot.text, "git status")
    }

    func testAFixedWordIsKeptWhenTheRecogniserStillHearsItWrong() {
        var spot = spot("say")
        spot.hear("hello wurld")
        let wurld = (spot.text as NSString).range(of: "wurld")
        edit(&spot, to: "o", at: wurld.location + 1, replacing: 1)
        XCTAssertEqual(spot.text, "say hello world")
        moveCaret(&spot, to: spot.text.utf16.count)
        spot.hear("hello wurld again")
        XCTAssertEqual(spot.text, "say hello world again")
    }

    func testARevisionOfAKeptWordIsIgnored() {
        var spot = spot("")
        spot.hear("their car")
        edit(&spot, to: "!", at: spot.text.utf16.count)
        spot.hear("there car is red")
        XCTAssertEqual(spot.text, "their car! is red")
    }

    func testTheFinalPassChangesOnlyTheWordsSinceTheLastEdit() {
        var spot = spot("note:")
        spot.hear("buy milk")
        edit(&spot, to: "", at: 0, replacing: 5)
        moveCaret(&spot, to: spot.text.utf16.count)
        spot.hear("buy milk and egg")
        XCTAssertEqual(spot.text, " buy milk and egg")
        spot.hear("buy milk and eggs")
        XCTAssertEqual(spot.text, " buy milk and eggs")
    }

    func testTheChangingRangeIsTheWordStillBeingSpoken() {
        var spot = spot("go")
        spot.hear("to")
        spot.hear("to the")
        XCTAssertEqual((spot.text as NSString).substring(with: spot.changingRange), "the")
        spot.hear("to the shop")
        XCTAssertEqual((spot.text as NSString).substring(with: spot.changingRange), "shop")
    }

    func testASelectionBeforeTheWordsStaysPut() {
        var spot = spot("a")
        spot.selectionChanged(to: NSRange(location: 0, length: 1))
        spot.hear("b")
        XCTAssertEqual(spot.text, "a b")
        XCTAssertEqual(spot.selection, NSRange(location: 0, length: 1))
    }

    func testAnEditIsFoundWhereTheCaretLeftIt() {
        func edit(_ old: String, _ new: String, caret: Int) -> (NSRange, String) {
            let found = GhosttyComposerModel.edit(from: old, to: new, caret: NSRange(location: caret, length: 0))
            return (found.range, found.replacement)
        }
        XCTAssertTrue(edit("ab", "abb", caret: 2) == (NSRange(location: 1, length: 0), "b"))
        XCTAssertTrue(edit("ab", "abb", caret: 3) == (NSRange(location: 2, length: 0), "b"))
        XCTAssertTrue(edit("abb", "ab", caret: 1) == (NSRange(location: 1, length: 1), ""))
        XCTAssertTrue(edit("say wurld", "say world", caret: 6) == (NSRange(location: 5, length: 1), "o"))
        XCTAssertTrue(edit("", "git ", caret: 4) == (NSRange(location: 0, length: 0), "git "))
        XCTAssertTrue(edit("abab", "ab", caret: 0) == (NSRange(location: 0, length: 2), ""))
    }

    /// A replacement can't move along a run of the same characters; it stays where the strings differ.
    func testAReplacementIsNotMovedToTheCaret() {
        let found = GhosttyComposerModel.edit(from: "bbaa a", to: "bbb a", caret: NSRange(location: 2, length: 0))
        XCTAssertEqual(found.range, NSRange(location: 2, length: 2))
        XCTAssertEqual(found.replacement, "b")
    }

    /// Every edit found turns the old text into the new one, wherever the caret is.
    func testEveryEditFoundReproducesTheNewText() {
        let texts = ["", "a", "b", "ab", "ba", "aa", "bb", "aab", "abb", "bba", "abab", "bbaa a", "bbb a", "a a"]
        for old in texts {
            for new in texts {
                for caret in 0...(new as NSString).length {
                    let caretRange = NSRange(location: caret, length: 0)
                    let found = GhosttyComposerModel.edit(from: old, to: new, caret: caretRange)
                    let made = (old as NSString).replacingCharacters(in: found.range, with: found.replacement)
                    XCTAssertEqual(made, new, "\(old) -> \(new), caret \(caret)")
                }
            }
        }
    }
}
