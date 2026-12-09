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
        let portrait = CGSize(width: 402, height: 874)
        let highest = AgentSheetDetents.TypingTop(top: 120, screen: portrait)
        func follow(_ top: CGFloat, from typingTop: AgentSheetDetents.TypingTop?) -> (AgentSheetDetents.TypingTop?, Bool) {
            let followed = AgentSheetDetents.follow(top: top, screen: portrait, typingTop: typingTop)
            return (followed.typingTop, followed.dropsKeyboard)
        }

        XCTAssertTrue(follow(500, from: nil) == (AgentSheetDetents.TypingTop(top: 500, screen: portrait), false))
        XCTAssertTrue(follow(100, from: highest) == (AgentSheetDetents.TypingTop(top: 100, screen: portrait), false))
        XCTAssertTrue(follow(120 + slack, from: highest) == (highest, false))
        XCTAssertTrue(follow(121 + slack, from: highest) == (nil, true))
    }

    /// Turning the phone moves the typing drawer's top with no drag: back in portrait from landscape, where it
    /// stood at the screen's top, it stands lower without the keyboard going, and a drag from there still drops it.
    func testTurningThePhoneDoesNotDropTheTypingDrawersKeyboard() {
        let slack = AgentSheetDetents.typingDragSlack
        let portrait = CGSize(width: 402, height: 874)
        let landscape = CGSize(width: 874, height: 402)
        let inLandscape = AgentSheetDetents.follow(
            top: 0, screen: landscape, typingTop: AgentSheetDetents.TypingTop(top: 119, screen: portrait)
        )
        XCTAssertEqual(inLandscape.typingTop, AgentSheetDetents.TypingTop(top: 0, screen: landscape))
        XCTAssertFalse(inLandscape.dropsKeyboard)

        let backInPortrait = AgentSheetDetents.follow(top: 124, screen: portrait, typingTop: inLandscape.typingTop)
        XCTAssertEqual(backInPortrait.typingTop, AgentSheetDetents.TypingTop(top: 124, screen: portrait))
        XCTAssertFalse(backInPortrait.dropsKeyboard)

        let dragged = AgentSheetDetents.follow(top: 125 + slack, screen: portrait, typingTop: backInPortrait.typingTop)
        XCTAssertNil(dragged.typingTop)
        XCTAssertTrue(dragged.dropsKeyboard)
    }
}
