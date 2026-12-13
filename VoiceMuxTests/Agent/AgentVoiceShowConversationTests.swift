import XCTest
@testable import VoiceMux

/// The voice screen's "Show conversation" button stands in for the swipe down only where that swipe can't work: a
/// short (landscape) screen, with a drawer behind to go to.
final class AgentVoiceShowConversationTests: XCTestCase {
    func testOnlyAShortScreenWithADrawerOffersIt() {
        XCTAssertTrue(AgentVoiceView.showsConversationButton(isShort: true, isDrawerAvailable: true))
        XCTAssertFalse(AgentVoiceView.showsConversationButton(isShort: false, isDrawerAvailable: true))
        XCTAssertFalse(AgentVoiceView.showsConversationButton(isShort: true, isDrawerAvailable: false))
    }
}
