@testable import VoiceMux
import XCTest

/// Backspace works while dictation runs: what it deletes stays deleted when the recogniser hears more, the caret
/// stays where the deletion left it, and the next words go in there.
@MainActor
final class ComposerDictationBackspaceTests: XCTestCase {
    private func spot(_ text: String) -> GhosttyComposerDictationSpot {
        GhosttyComposerDictationSpot(text: text, caret: NSRange(location: text.utf16.count, length: 0))
    }

    /// Deletes `length` characters before the caret, as the keyboard's delete key does.
    private func backspace(_ spot: inout GhosttyComposerDictationSpot, characters length: Int = 1) {
        let end = spot.selection.location
        spot.edit(NSRange(location: end - length, length: length), replacement: "")
    }

    func testBackspaceInTheWordBeingSpokenIsNotUndoneByTheNextResult() {
        var spot = spot("echo")
        spot.hear("hello wor")
        backspace(&spot)
        XCTAssertEqual(spot.text, "echo hello wo")
        XCTAssertEqual(spot.selection, NSRange(location: 13, length: 0))
        spot.hear("hello world")
        XCTAssertEqual(spot.text, "echo hello wo")
        spot.hear("hello world again")
        XCTAssertEqual(spot.text, "echo hello wo again")
        XCTAssertEqual(spot.caret, NSRange(location: 19, length: 0))
    }

    func testBackspacingAWordAtTheEndWhileWordsStreamIn() {
        var spot = spot("echo")
        spot.hear("one two three")
        backspace(&spot, characters: " three".utf16.count)
        XCTAssertEqual(spot.text, "echo one two")
        spot.hear("one two three four")
        XCTAssertEqual(spot.text, "echo one two four")
        backspace(&spot)
        backspace(&spot)
        XCTAssertEqual(spot.text, "echo one two fo")
        spot.hear("one two three four five")
        XCTAssertEqual(spot.text, "echo one two fo five")
    }

    func testSelectingAndDeletingKeepsTheCaretThereForTheNextWords() {
        var spot = spot("")
        spot.hear("alpha beta gamma")
        let beta = (spot.text as NSString).range(of: "beta ")
        spot.selectionChanged(to: beta)
        spot.edit(beta, replacement: "")
        XCTAssertEqual(spot.text, "alpha gamma")
        XCTAssertEqual(spot.selection, NSRange(location: beta.location, length: 0))
        spot.hear("alpha beta gamma delta")
        XCTAssertEqual(spot.text, "alpha delta gamma")
        XCTAssertEqual(spot.caret, NSRange(location: 11, length: 0))
    }

    func testBackspaceIsFoundAtTheCaretInARunOfTheSameLetter() {
        let found = GhosttyComposerModel.edit(from: "echo all", to: "echo al", caret: NSRange(location: 7, length: 0))
        XCTAssertEqual(found.range, NSRange(location: 7, length: 1))
        XCTAssertEqual(found.replacement, "")
    }
}
