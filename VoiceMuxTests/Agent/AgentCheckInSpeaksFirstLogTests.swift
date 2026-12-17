import XCTest
@testable import VoiceMux

/// The check-in opening's log says whether the agent speaks first, as the Agent Prompt page last read or saved its
/// first message: "unknown" until then.
@MainActor
final class AgentCheckInSpeaksFirstLogTests: XCTestCase {
    private let suite = "AgentCheckInSpeaksFirstLogTests"
    private lazy var defaults = UserDefaults(suiteName: suite)!

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func editor() -> ElevenLabsPromptEditorModel {
        let keys = InMemoryElevenLabsKeyStore(apiKey: "sk_key")
        let access = ElevenLabsAccess(keyStore: keys, http: FakeElevenLabsAgent())
        let editor = ElevenLabsPromptEditorModel(agentID: "agent_1", access: access) { _ in }
        editor.greetingDefaults = defaults
        return editor
    }

    func testUnknownUntilThePromptPageReadsTheAgent() {
        XCTAssertEqual(ElevenLabsCheckInOpening.speaksFirst(agentID: "agent_1", defaults), "unknown")
    }

    func testLoadingNotesAFirstMessageWithoutThePlaceholder() async {
        let editor = editor()
        await editor.load()
        XCTAssertEqual(ElevenLabsCheckInOpening.speaksFirst(agentID: "agent_1", defaults), "no")
        XCTAssertEqual(ElevenLabsCheckInOpening.speaksFirst(agentID: "agent_2", defaults), "unknown")
    }

    func testSavingThePlaceholderNotesYes() async {
        let editor = editor()
        await editor.load()
        editor.letCheckInsSpeakFirst()
        await editor.save()
        XCTAssertEqual(editor.saveState, .saved)
        XCTAssertEqual(ElevenLabsCheckInOpening.speaksFirst(agentID: "agent_1", defaults), "yes")
    }
}
