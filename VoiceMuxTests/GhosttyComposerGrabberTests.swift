import XCTest
@testable import VoiceMux

final class GhosttyComposerGrabberTests: XCTestCase {
    func testKeyboardUpDragHidesKeyboard() {
        let g = GhosttyComposerGrabber(closesComposer: true, isCloseAllowed: true, isSoftwareKeyboardVisible: true, isDictationActive: false, isKeyboardDismissalActive: false)
        XCTAssertTrue(g.isShown)
        XCTAssertEqual(g.dragAction, .hideKeyboard)
        XCTAssertEqual(g.hint, "Drag down to hide keyboard")
        XCTAssertEqual(g.accessibilityActions, [.hideKeyboard, .closeComposer])
    }

    func testKeyboardDownDragClosesComposer() {
        let g = GhosttyComposerGrabber(closesComposer: true, isCloseAllowed: true, isSoftwareKeyboardVisible: false, isDictationActive: false, isKeyboardDismissalActive: false)
        XCTAssertTrue(g.isShown)
        XCTAssertEqual(g.dragAction, .closeComposer)
        XCTAssertEqual(g.hint, "Drag down to close")
        XCTAssertEqual(g.swipeUpAction, .showKeyboard)
        XCTAssertEqual(g.accessibilityActions, [.showKeyboard, .closeComposer])
    }

    func testSwipeUpDoesNothingWithTheKeyboardUp() {
        let g = GhosttyComposerGrabber(closesComposer: true, isCloseAllowed: true, isSoftwareKeyboardVisible: true, isDictationActive: false, isKeyboardDismissalActive: false)
        XCTAssertNil(g.swipeUpAction)
    }

    func testAgentComposerWithKeyboardDownTakesASwipeUp() {
        let g = GhosttyComposerGrabber(closesComposer: false, isCloseAllowed: true, isSoftwareKeyboardVisible: false, isDictationActive: false, isKeyboardDismissalActive: false)
        XCTAssertEqual(g.swipeUpAction, .showKeyboard)
    }

    func testSwipeUpDoesNothingWhileDictatingOrSending() {
        let dictating = GhosttyComposerGrabber(closesComposer: true, isCloseAllowed: true, isSoftwareKeyboardVisible: false, isDictationActive: true, isKeyboardDismissalActive: false)
        XCTAssertNil(dictating.swipeUpAction)
        let sending = GhosttyComposerGrabber(closesComposer: true, isCloseAllowed: false, isSoftwareKeyboardVisible: false, isDictationActive: false, isKeyboardDismissalActive: false)
        XCTAssertNil(sending.swipeUpAction)
    }

    /// Dictation keeps the composer's layout: the grabber still hides the keyboard, but can't close the composer.
    func testWhileDictatingTheGrabberOnlyHidesTheKeyboard() {
        let keyboardUp = GhosttyComposerGrabber(
            closesComposer: true, isCloseAllowed: true, isSoftwareKeyboardVisible: true,
            isDictationActive: true, isKeyboardDismissalActive: false
        )
        XCTAssertTrue(keyboardUp.isShown)
        XCTAssertEqual(keyboardUp.dragAction, .hideKeyboard)
        let keyboardDown = GhosttyComposerGrabber(
            closesComposer: true, isCloseAllowed: true, isSoftwareKeyboardVisible: false,
            isDictationActive: true, isKeyboardDismissalActive: false
        )
        XCTAssertFalse(keyboardDown.isShown)
        XCTAssertNil(keyboardDown.dragAction)
        XCTAssertEqual(keyboardDown.accessibilityActions, [])
    }

    func testWhileKeyboardDismissingGrabberIsInert() {
        let g = GhosttyComposerGrabber(closesComposer: true, isCloseAllowed: true, isSoftwareKeyboardVisible: true, isDictationActive: false, isKeyboardDismissalActive: true)
        XCTAssertNil(g.dragAction)
    }

    func testAgentComposerWithKeyboardDownShowsNoGrabber() {
        let g = GhosttyComposerGrabber(closesComposer: false, isCloseAllowed: true, isSoftwareKeyboardVisible: false, isDictationActive: false, isKeyboardDismissalActive: false)
        XCTAssertFalse(g.isShown)
        XCTAssertNil(g.dragAction)
    }

    func testAgentComposerWithKeyboardUpOnlyHidesKeyboard() {
        let g = GhosttyComposerGrabber(closesComposer: false, isCloseAllowed: true, isSoftwareKeyboardVisible: true, isDictationActive: false, isKeyboardDismissalActive: false)
        XCTAssertEqual(g.dragAction, .hideKeyboard)
        XCTAssertEqual(g.accessibilityActions, [.hideKeyboard])
    }

    func testKeyboardDownWhileSendingOffersNothing() {
        let g = GhosttyComposerGrabber(closesComposer: true, isCloseAllowed: false, isSoftwareKeyboardVisible: false, isDictationActive: false, isKeyboardDismissalActive: false)
        XCTAssertFalse(g.isShown)
        XCTAssertNil(g.dragAction)
        XCTAssertEqual(g.accessibilityActions, [])
    }

    func testKeyboardUpWhileSendingOnlyHidesKeyboard() {
        let g = GhosttyComposerGrabber(closesComposer: true, isCloseAllowed: false, isSoftwareKeyboardVisible: true, isDictationActive: false, isKeyboardDismissalActive: false)
        XCTAssertTrue(g.isShown)
        XCTAssertEqual(g.dragAction, .hideKeyboard)
        XCTAssertEqual(g.hint, "Drag down to hide keyboard")
        XCTAssertEqual(g.accessibilityActions, [.hideKeyboard])
    }
}
