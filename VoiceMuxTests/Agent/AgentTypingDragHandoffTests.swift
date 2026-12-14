import XCTest

@testable import VoiceMux

/// Opening the drawer over the terminal's keyboard on iOS 18: the composer reported focus before its keyboard came,
/// the sheet moved during the handoff, and that move read as a drag that dropped the keyboard (LogPrivacyUITests on
/// 18.6, about 1 run in 9, docked the drawer as it opened).
final class AgentTypingDragHandoffTests: XCTestCase {
    private let screen = CGSize(width: 402, height: 874)

    func testNoDragIsFollowedUntilTheComposersKeyboardHasCome() {
        XCTAssertFalse(AgentSheetDetents.followsTypingDrag(
            isComposerFocused: true, hasComposerKeyboard: false, isKeyboardMoving: false
        ))
        XCTAssertTrue(AgentSheetDetents.followsTypingDrag(
            isComposerFocused: true, hasComposerKeyboard: true, isKeyboardMoving: false
        ))
    }

    func testNoDragIsFollowedWhileTheKeyboardMovesOrWithoutFocus() {
        XCTAssertFalse(AgentSheetDetents.followsTypingDrag(
            isComposerFocused: true, hasComposerKeyboard: true, isKeyboardMoving: true
        ))
        XCTAssertFalse(AgentSheetDetents.followsTypingDrag(
            isComposerFocused: false, hasComposerKeyboard: true, isKeyboardMoving: false
        ))
    }

    func testAKeyboardIsShownOnlyWhenItEndsOnScreen() {
        let shown = CGRect(x: 0, y: 583, width: 402, height: 291)
        let gone = CGRect(x: 0, y: 874, width: 402, height: 291)
        XCTAssertTrue(AgentSheetDetents.isKeyboardShown(endFrame: shown, screen: screen))
        XCTAssertFalse(AgentSheetDetents.isKeyboardShown(endFrame: gone, screen: screen))
        XCTAssertFalse(AgentSheetDetents.isKeyboardShown(endFrame: .zero, screen: screen))
        XCTAssertFalse(AgentSheetDetents.isKeyboardShown(endFrame: nil, screen: screen))
    }
}
