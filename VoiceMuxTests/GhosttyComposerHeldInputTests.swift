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
}
