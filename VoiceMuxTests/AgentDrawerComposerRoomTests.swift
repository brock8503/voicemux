import XCTest
@testable import VoiceMux

/// The drawer's composer gets the drawer's height under the top bar's margin, less the other rows over it.
final class AgentDrawerComposerRoomTests: XCTestCase {
    func testNothingUntilLaidOut() {
        XCTAssertNil(AgentDrawerComposerRoom().composerRoom(topMargin: 40))
    }

    func testTheTranscriptAndComposerShareWhatTheyAreOffered() {
        let room = AgentDrawerComposerRoom(container: 500, stack: 500, transcript: 300, composer: 200)
        XCTAssertEqual(room.composerRoom(topMargin: 40), 460)
    }

    func testOtherRowsComeOff() {
        let room = AgentDrawerComposerRoom(container: 500, stack: 500, transcript: 260, composer: 200)
        XCTAssertEqual(room.composerRoom(topMargin: 40), 420)
    }

    func testAStackTallerThanItsRoomStillGetsWhatFits() {
        // The banner's margin and a tall composer run past the drawer: the room is what the drawer offers.
        let room = AgentDrawerComposerRoom(container: 400, stack: 520, transcript: 300, composer: 220)
        XCTAssertEqual(room.composerRoom(topMargin: 300), 100)
    }
}
