import UIKit
import XCTest
@testable import VoiceMux

/// A quick tap on the word the spelling row already offers is the composer's own: left to the text view it lands on
/// the caret, where iOS shows its edit menu over the row. The text view's gestures wait on it, whatever their class.
@MainActor
final class ComposerWordTapTests: XCTestCase {
    /// "so teh please": the caret on "teh" (3 to 6), its replacements offered.
    private func offering() -> ComposerSpellingModel {
        let checker = ComposerSpellChecker(vocabulary: ComposerVocabulary(), language: "en_US")
        let spelling = ComposerSpellingModel(checker: checker)
        let field = UITextView()
        field.text = "so teh please"
        field.selectedRange = NSRange(location: 6, length: 0)
        spelling.selectionDidChange(in: field)
        XCTAssertEqual(spelling.choices?.misspelling.word, "teh")
        return spelling
    }

    func testTheOfferedWordIsTheRowsWord() {
        XCTAssertEqual(offering().offeredWord, NSRange(location: 3, length: 3))
    }

    func testWithNoRowShowingNoWordIsOffered() {
        let spelling = offering()
        spelling.dismiss()
        XCTAssertNil(spelling.offeredWord)
    }

    /// A tap is the word's when it lands on its letters, give or take a fingertip; one in the empty space past the
    /// end of the text, which iOS maps to the word's end, is not.
    func testATouchIsOnTheWordOnlyOverItsLetters() throws {
        let field = UITextView(frame: CGRect(x: 0, y: 0, width: 364, height: 36))
        field.font = VoiceMuxFont.uiTerminalInput
        field.textContainerInset = UIEdgeInsets(top: 5, left: 0, bottom: 5, right: 0)
        field.text = "so teh"
        field.layoutIfNeeded()
        let word = NSRange(location: 3, length: 3)
        let letters = try XCTUnwrap(ComposerCaretTapRecognizer.lettersRect(of: word, in: field))
        let middle = CGPoint(x: letters.midX, y: letters.midY)
        func isOn(_ past: CGFloat) -> Bool {
            let across = past < 0 ? letters.minX + past : past > 0 ? letters.maxX + past : middle.x
            return ComposerCaretTapRecognizer.touch(at: CGPoint(x: across, y: middle.y), isOn: word, in: field)
        }
        XCTAssertTrue(isOn(0), "the middle of its letters")
        XCTAssertTrue(isOn(4), "just past its last letter")
        XCTAssertFalse(isOn(60), "the empty space past the text")
        XCTAssertFalse(isOn(-20), "the word before")
    }

    func testTheTextViewsGesturesWaitOnItButNotOthers() throws {
        let field = UITextView()
        ComposerCaretTapRecognizer.install(on: field) { NSRange(location: 0, length: 1) }
        let recognizer = try XCTUnwrap(field.gestureRecognizers?.compactMap { $0 as? ComposerCaretTapRecognizer }.first)
        let tap = UITapGestureRecognizer()
        let press = UILongPressGestureRecognizer()
        field.addGestureRecognizer(tap)
        field.addGestureRecognizer(press)
        XCTAssertTrue(recognizer.gestureRecognizer(recognizer, shouldBeRequiredToFailBy: tap))
        XCTAssertTrue(
            recognizer.gestureRecognizer(recognizer, shouldBeRequiredToFailBy: press), "iOS caret tap: no tap class"
        )
        XCTAssertFalse(recognizer.gestureRecognizer(recognizer, shouldBeRequiredToFailBy: recognizer))
        XCTAssertFalse(
            recognizer.gestureRecognizer(recognizer, shouldBeRequiredToFailBy: UITapGestureRecognizer()),
            "a tap elsewhere doesn't wait"
        )
    }
}
