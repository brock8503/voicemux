import SwiftUI
import XCTest

@testable import VoiceMux

final class AgentSheetDetentsTests: XCTestCase {
    func testDetentsFollowAvailabilityAndTheKeyboard() {
        XCTAssertEqual(AgentSheetDetents.detents(isDrawerAvailable: true, isComposerFocused: false), [.medium, .large])
        XCTAssertEqual(AgentSheetDetents.detents(isDrawerAvailable: true, isComposerFocused: true), [.medium])
        XCTAssertEqual(AgentSheetDetents.detents(isDrawerAvailable: false, isComposerFocused: false), [.large])
        XCTAssertEqual(AgentSheetDetents.detents(isDrawerAvailable: false, isComposerFocused: true), [.large])
    }

    func testPresentationMapsToDetent() {
        XCTAssertEqual(AgentSheetDetents.detent(for: .expanded), .medium)
        XCTAssertEqual(AgentSheetDetents.detent(for: .voice), .large)
        XCTAssertNil(AgentSheetDetents.detent(for: .docked))
        XCTAssertNil(AgentSheetDetents.detent(for: .hidden))
    }

    private func change(
        to detent: PresentationDetent,
        from presentation: AgentPresentation,
        mode: AgentMode = .text,
        isLive: Bool = true,
        isComposerFocused: Bool = false
    ) -> AgentSheetDetents.Change {
        AgentSheetDetents.change(
            to: detent, presentation: presentation, mode: mode, isLive: isLive, isComposerFocused: isComposerFocused
        )
    }

    func testDraggingTextUpStartsVoice() {
        XCTAssertEqual(change(to: .large, from: .expanded, mode: .text), .startVoice)
        XCTAssertEqual(change(to: .large, from: .expanded, mode: .voice, isLive: false), .startVoice,
                       "a voice conversation that has ended starts again")
    }

    func testDraggingLiveVoiceDrawerUpShowsVoice() {
        XCTAssertEqual(change(to: .large, from: .expanded, mode: .voice), .present(.voice))
    }

    func testDraggingVoiceDownShowsTheDrawerInVoiceMode() {
        XCTAssertEqual(change(to: .medium, from: .voice, mode: .voice), .present(.expanded))
    }

    func testKeyboardPinsTheDrawer() {
        XCTAssertEqual(change(to: .large, from: .expanded, isComposerFocused: true), .none)
    }

    func testSameDetentIsNoChange() {
        XCTAssertEqual(change(to: .medium, from: .expanded), .none)
        XCTAssertEqual(change(to: .large, from: .voice, mode: .voice), .none)
    }

    /// VoiceOver's escape steps down one level: voice to the drawer where one is hosted, else to the dock; the
    /// drawer to the dock.
    func testEscapeStepsDownFromVoiceToTheDrawerThenTheDock() {
        XCTAssertEqual(AgentSheetDetents.escape(from: .voice, isDrawerAvailable: true), .expanded)
        XCTAssertEqual(AgentSheetDetents.escape(from: .voice, isDrawerAvailable: false), .docked)
        XCTAssertEqual(AgentSheetDetents.escape(from: .expanded, isDrawerAvailable: true), .docked)
        XCTAssertNil(AgentSheetDetents.escape(from: .docked, isDrawerAvailable: true))
    }

    /// A drag pulling the typing drawer more than the slack below its highest drops the keyboard; the keyboard's own
    /// rise (the top going up) and a nudge don't.
    func testADragDownOfTheTypingDrawerDropsTheKeyboard() {
        let slack = AgentSheetDetents.typingDragSlack
        XCTAssertFalse(AgentSheetDetents.dropsKeyboard(top: 500, typingTop: nil))
        XCTAssertFalse(AgentSheetDetents.dropsKeyboard(top: 100, typingTop: 120))
        XCTAssertFalse(AgentSheetDetents.dropsKeyboard(top: 120 + slack, typingTop: 120))
        XCTAssertTrue(AgentSheetDetents.dropsKeyboard(top: 121 + slack, typingTop: 120))
    }
}
