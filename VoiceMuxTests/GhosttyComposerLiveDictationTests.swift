import XCTest
@testable import VoiceMux

/// The draft while dictating: the draft as it was and the settled words, then the words still changing.
final class GhosttyComposerLiveDictationTests: XCTestCase {
    private func merged(_ snapshot: String, _ heard: String) -> String {
        GhosttyComposerDictationDraft.merging(snapshot: snapshot, hypothesis: heard)
    }

    func testBeforeAnythingIsHeardTheDraftShowsAsItWas() {
        let live = GhosttyComposerLiveDictation(snapshot: "Fix the test")

        XCTAssertEqual(live.text, "Fix the test")
        XCTAssertEqual(String(live.settledText), "Fix the test")
        XCTAssertEqual(live.changingText, "")
    }

    func testTheFirstHearingIsAllStillChanging() {
        var live = GhosttyComposerLiveDictation(snapshot: "Fix the test")

        live.update(draft: merged("Fix the test", "and then"))

        XCTAssertEqual(live.text, "Fix the test and then")
        XCTAssertEqual(String(live.settledText), "Fix the test ")
        XCTAssertEqual(String(live.changingText), "and then")
    }

    func testWordsTwoHearingsAgreeOnSettleAndTheWordBeingSpokenKeepsChanging() {
        var live = GhosttyComposerLiveDictation(snapshot: "")

        live.update(draft: "and then run the focus")
        live.update(draft: "and then run the focused tests")

        XCTAssertEqual(String(live.settledText), "and then run the ")
        XCTAssertEqual(String(live.changingText), "focused tests")
        XCTAssertEqual(live.settledHeard, "and then run the")
    }

    func testARepeatedHearingStillLeavesItsLastWordChanging() {
        var live = GhosttyComposerLiveDictation(snapshot: "")

        live.update(draft: "run the tests")
        live.update(draft: "run the tests")

        XCTAssertEqual(String(live.settledText), "run the ")
        XCTAssertEqual(String(live.changingText), "tests")
    }

    func testARevisedEarlierWordMovesTheSettledPartBack() {
        var live = GhosttyComposerLiveDictation(snapshot: "")

        live.update(draft: "for the run the tests")
        live.update(draft: "for the run the tests now")
        XCTAssertEqual(String(live.settledText), "for the run the tests ")

        live.update(draft: "first run the tests now")

        XCTAssertEqual(String(live.settledText), "")
        XCTAssertEqual(String(live.changingText), "first run the tests now")
    }

    func testTheSettledPartOfWhatWasHeardLeavesOutTheDraft() {
        var live = GhosttyComposerLiveDictation(snapshot: "git status")

        live.update(draft: merged("git status", "then commit"))
        live.update(draft: merged("git status", "then commit it"))

        XCTAssertEqual(live.settledHeard, "then commit")
        XCTAssertEqual(String(live.changingText), "it")
    }

    func testAHearingThatSharesNothingOrIsEmptyDoesNotCrash() {
        var live = GhosttyComposerLiveDictation(snapshot: "")

        live.update(draft: "")
        live.update(draft: "yes")
        live.update(draft: "no")

        XCTAssertEqual(String(live.changingText), "no")
    }
}
