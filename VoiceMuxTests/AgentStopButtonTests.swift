@testable import VoiceMux
import XCTest

/// The agent's stop X: shown beside the orb only while a conversation is open, its glyph in the column over the
/// terminal toolbar's compose key.
@MainActor
final class AgentStopButtonTests: XCTestCase {
    func testItShowsOnlyWhileTheConversationIsLiveOrConnecting() {
        XCTAssertTrue(AgentStopButton.isShown(.live))
        XCTAssertTrue(AgentStopButton.isShown(.connecting))
        XCTAssertFalse(AgentStopButton.isShown(.idle))
        XCTAssertFalse(AgentStopButton.isShown(.ended(reason: nil)))
        XCTAssertFalse(AgentStopButton.isShown(.failed(message: "x")))
    }

    func testTheGlyphMovesFromItsSlotToTheComposeKeysColumn() {
        XCTAssertEqual(AgentStopButton.glyphShift(column: 337.5, slotMidX: 322, slotWidth: 44), 15.5)
        XCTAssertEqual(AgentStopButton.glyphShift(column: 330, slotMidX: 330, slotWidth: 40), 0)
    }

    func testTheGlyphStaysInItsSlotWhenTheColumnIsFarOrUnknown() {
        XCTAssertEqual(AgentStopButton.glyphShift(column: 500, slotMidX: 322, slotWidth: 44), 22)
        XCTAssertEqual(AgentStopButton.glyphShift(column: 100, slotMidX: 322, slotWidth: 44), -22)
        XCTAssertEqual(AgentStopButton.glyphShift(column: nil, slotMidX: 322, slotWidth: 44), 0)
        XCTAssertEqual(AgentStopButton.glyphShift(column: 330, slotMidX: nil, slotWidth: 44), 0)
    }

    func testTheComposeKeysCentreIsItsKeyNotItsTouchArea() {
        // The key's frame takes touches over the group's padding (5) and half its gap (1) as well.
        XCTAssertEqual(AgentStopColumn.keyMidX(frameMinX: 311, leadingInset: 5, keyWidth: 38), 335)
    }
}
