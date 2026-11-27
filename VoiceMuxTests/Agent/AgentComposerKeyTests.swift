import UIKit
import XCTest
@testable import VoiceMux

final class AgentComposerKeyTests: XCTestCase {
    func testReturnSends() {
        XCTAssertEqual(AgentComposerKey.action(keyCode: .keyboardReturnOrEnter, modifiers: [], isComposing: false), .send)
        XCTAssertEqual(AgentComposerKey.action(keyCode: .keypadEnter, modifiers: [], isComposing: false), .send)
    }

    func testShiftReturnInsertsNewline() {
        XCTAssertEqual(AgentComposerKey.action(keyCode: .keyboardReturnOrEnter, modifiers: .shift, isComposing: false), .newline)
    }

    func testCapsLockStillSends() {
        XCTAssertEqual(AgentComposerKey.action(keyCode: .keyboardReturnOrEnter, modifiers: .alphaShift, isComposing: false), .send)
    }

    func testOtherModifiersAndKeysGoToTheTextView() {
        XCTAssertEqual(AgentComposerKey.action(keyCode: .keyboardReturnOrEnter, modifiers: .command, isComposing: false), .textView)
        XCTAssertEqual(AgentComposerKey.action(keyCode: .keyboardReturnOrEnter, modifiers: [.shift, .alternate], isComposing: false), .textView)
        XCTAssertEqual(AgentComposerKey.action(keyCode: .keyboardA, modifiers: [], isComposing: false), .textView)
    }

    func testReturnConfirmingACompositionGoesToTheTextView() {
        XCTAssertEqual(AgentComposerKey.action(keyCode: .keyboardReturnOrEnter, modifiers: [], isComposing: true), .textView)
    }
}
