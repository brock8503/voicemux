import XCTest
@testable import VoiceMux

@MainActor
final class GhosttyComposerHeldInputTests: XCTestCase {
    func testOfferedHeldInputOpensTheComposerMarked() {
        let composer = GhosttyComposerModel()
        composer.offerHeldInput("abc")
        XCTAssertEqual(composer.draft, "abc")
        XCTAssertTrue(composer.isHeldInput)
        XCTAssertTrue(composer.isPresented)
    }

    func testHeldInputMarkClearsOnEmptyDraftAndClose() {
        let composer = GhosttyComposerModel()
        composer.offerHeldInput("abc")
        composer.draft = "ab"
        XCTAssertTrue(composer.isHeldInput)
        composer.draft = ""
        XCTAssertFalse(composer.isHeldInput)

        composer.offerHeldInput("abc")
        composer.close()
        XCTAssertFalse(composer.isHeldInput)
    }

    func testOfferedHeldInputFollowsADraftAlreadyWritten() {
        let composer = GhosttyComposerModel()
        composer.draft = "note"
        composer.offerHeldInput("ls")
        XCTAssertEqual(composer.draft, "note ls")
    }

    func testEmptyHeldInputOffersNothing() {
        let composer = GhosttyComposerModel()
        composer.offerHeldInput("")
        XCTAssertFalse(composer.isHeldInput)
        XCTAssertFalse(composer.isPresented)
    }

    /// An insert alias puts its text where the composer's caret is when it opens: after the draft.
    func testInsertedTextFollowsTheDraftAndOpensTheComposer() {
        let composer = GhosttyComposerModel()
        composer.insert("git commit -m ")
        XCTAssertEqual(composer.draft, "git commit -m ")
        XCTAssertTrue(composer.isPresented)
        XCTAssertFalse(composer.isHeldInput)

        composer.insert("\"fix\"")
        XCTAssertEqual(composer.draft, "git commit -m \"fix\"")
    }

    /// Once the field has reported its caret, an insert goes there, and the caret follows the inserted text.
    func testInsertedTextGoesAtTheCaret() {
        let composer = GhosttyComposerModel()
        composer.draft = "git commit"
        composer.draftSelection = NSRange(location: 3, length: 0)
        composer.insert(" -a")
        XCTAssertEqual(composer.draft, "git -a commit")
        XCTAssertEqual(composer.draftSelection, NSRange(location: 6, length: 0))
        XCTAssertEqual(composer.caretAfterInsert(showing: "git -a commit"), NSRange(location: 6, length: 0))
        XCTAssertNil(composer.caretAfterInsert(showing: "something else"))
    }

    /// A selection is replaced by the inserted text; offsets are the field's UTF-16 ones.
    func testInsertedTextReplacesTheSelection() {
        let composer = GhosttyComposerModel()
        composer.draft = "say 👋 hello"
        composer.draftSelection = NSRange(location: 7, length: 5)
        composer.insert("bye")
        XCTAssertEqual(composer.draft, "say 👋 bye")
        XCTAssertEqual(composer.draftSelection, NSRange(location: 10, length: 0))
    }

    /// A caret the draft has since outgrown, as after the draft was cleared, leaves the insert at the end.
    func testInsertWithAStaleCaretAppends() {
        let composer = GhosttyComposerModel()
        composer.draft = "ls"
        composer.draftSelection = NSRange(location: 20, length: 0)
        composer.insert(" -la")
        XCTAssertEqual(composer.draft, "ls -la")
        XCTAssertEqual(composer.draftSelection, NSRange(location: 6, length: 0))
    }
}
