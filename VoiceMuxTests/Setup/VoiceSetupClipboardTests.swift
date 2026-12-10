import XCTest
@testable import VoiceMux

/// The Agent ID is taken from the clipboard as the user comes back from ElevenLabs, and only then: each read of
/// another app's text makes iOS ask to allow the paste, so the text is read at most once per trip.
@MainActor
final class VoiceSetupClipboardTests: XCTestCase {
    func testAnIDCopiedWhileAwayIsTakenOnReturn() {
        let pasteboard = CountingPasteboard()
        var clipboard = VoiceSetupClipboard()
        clipboard.noteLeft(changeCount: pasteboard.changeCount)
        pasteboard.copy("  agent_01jx4k2f\n")

        let (outcome, id) = clipboard.takeAgentID(fieldIsEmpty: true, from: pasteboard)

        XCTAssertEqual(outcome, .found)
        XCTAssertEqual(id, "agent_01jx4k2f")
        XCTAssertEqual(pasteboard.reads, 1)
    }

    /// Each of these would ask the user for nothing: the text isn't read at all.
    func testTheTextIsReadOnlyOnAReturnWithSomethingNewAndAnEmptyField() {
        let pasteboard = CountingPasteboard()
        pasteboard.copy("agent_old")
        var clipboard = VoiceSetupClipboard()

        // Never left.
        XCTAssertEqual(clipboard.takeAgentID(fieldIsEmpty: true, from: pasteboard).0, .notRead)

        // Left, but nothing was copied meanwhile.
        clipboard.noteLeft(changeCount: pasteboard.changeCount)
        XCTAssertEqual(clipboard.takeAgentID(fieldIsEmpty: true, from: pasteboard).0, .notRead)

        // Left and copied, but the field already has an ID.
        clipboard.noteLeft(changeCount: pasteboard.changeCount)
        pasteboard.copy("agent_new")
        XCTAssertEqual(clipboard.takeAgentID(fieldIsEmpty: false, from: pasteboard).0, .notRead)

        // Left, and what was copied isn't text.
        clipboard.noteLeft(changeCount: pasteboard.changeCount)
        pasteboard.copyPicture()
        XCTAssertEqual(clipboard.takeAgentID(fieldIsEmpty: true, from: pasteboard).0, .notRead)

        XCTAssertEqual(pasteboard.reads, 0)
    }

    func testEachReturnIsConsideredOnce() {
        let pasteboard = CountingPasteboard()
        var clipboard = VoiceSetupClipboard()
        clipboard.noteLeft(changeCount: pasteboard.changeCount)
        pasteboard.copy("hello")

        XCTAssertEqual(clipboard.takeAgentID(fieldIsEmpty: true, from: pasteboard).0, .notAnID)
        XCTAssertEqual(clipboard.takeAgentID(fieldIsEmpty: true, from: pasteboard).0, .notRead)
        XCTAssertEqual(pasteboard.reads, 1)
    }

    func testOnlyAnAgentIDIsTaken() {
        XCTAssertEqual(VoiceSetupClipboard.agentID(in: "agent_01jx-4k_2f"), "agent_01jx-4k_2f")
        XCTAssertEqual(VoiceSetupClipboard.agentID(in: "\tagent_1 "), "agent_1")
        for text in ["", "agent_", "Agent_1", "my agent_1", "agent_1 and more", "agent_1/x", "agent_é1",
                     "agent_" + String(repeating: "a", count: 200), "sk_live_123", "https://elevenlabs.io/agent_1"] {
            XCTAssertNil(VoiceSetupClipboard.agentID(in: text), text)
        }
    }
}

/// A pasteboard that counts reads of its text, the reads that would ask the user.
@MainActor
private final class CountingPasteboard: VoiceSetupPasteboard {
    private(set) var changeCount = 0
    private(set) var hasStrings = false
    private(set) var reads = 0
    private var text: String?

    var string: String? {
        reads += 1
        return text
    }

    func copy(_ text: String) {
        self.text = text
        hasStrings = true
        changeCount += 1
    }

    func copyPicture() {
        text = nil
        hasStrings = false
        changeCount += 1
    }
}
