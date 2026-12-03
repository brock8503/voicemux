@testable import VoiceMux
import XCTest

/// Every composer's empty field says the same thing.
final class ComposerPlaceholderTests: XCTestCase {
    func testEveryComposerSaysCompose() {
        XCTAssertEqual(GhosttyComposeBar.placeholder, "Compose\u{2026}")
        XCTAssertEqual(AgentAskBar.placeholder, GhosttyComposeBar.placeholder)
        XCTAssertEqual(AgentDockView.placeholder, GhosttyComposeBar.placeholder)
        XCTAssertEqual(AgentComposerView.placeholder(isEnabled: true), GhosttyComposeBar.placeholder)
    }

    func testVoiceOverNamesTheFieldByItsPlaceholder() {
        XCTAssertEqual(GhosttyComposeBar.accessibilityLabel(forPlaceholder: GhosttyComposeBar.placeholder), "Compose")
        XCTAssertEqual(
            GhosttyComposeBar.accessibilityLabel(forPlaceholder: AgentComposerView.placeholder(isEnabled: false)),
            "Start the conversation to type"
        )
    }
}
