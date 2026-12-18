import XCTest
@testable import VoiceMux

/// With no "Dictating" label beside the + any more, the live field's placeholder says how dictation is getting on
/// until the first words are in.
final class ComposerDictationPlaceholderTests: XCTestCase {
    func testTheLiveFieldSaysListeningWhileItListensAndThePhaseOtherwise() {
        XCTAssertEqual(GhosttyComposerDictationPhase.recording.liveFieldPlaceholder, "Listening\u{2026}")
        XCTAssertEqual(GhosttyComposerDictationPhase.preparing.liveFieldPlaceholder, "Preparing dictation\u{2026}")
        XCTAssertEqual(GhosttyComposerDictationPhase.starting.liveFieldPlaceholder, "Starting\u{2026}")
        XCTAssertEqual(GhosttyComposerDictationPhase.transcribing.liveFieldPlaceholder, "Transcribing\u{2026}")
    }
}
