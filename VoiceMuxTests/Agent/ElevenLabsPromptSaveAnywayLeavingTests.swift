import XCTest
@testable import VoiceMux

/// The leave prompt's Save Mine Anyway, for a conflict met while leaving the Agent Prompt page: it writes over the
/// other change, and the page leaves once the save is done (`saveState == .saved` is what the prompt checks).
/// Replaces the retired UI test ElevenLabsPromptEditorUITests.testBackDuringAConflictCanSaveMineAnywayAndLeave.
@MainActor
final class ElevenLabsPromptSaveAnywayLeavingTests: XCTestCase {
    func testSaveMineAnywayFromTheLeavePromptOverwritesAndLeaves() async {
        let fake = FakeElevenLabsAgent()
        let access = ElevenLabsAccess(keyStore: InMemoryElevenLabsKeyStore(apiKey: "sk_key"), http: fake)
        let editor = ElevenLabsPromptEditorModel(agentID: "agent_1", access: access) { _ in }
        await editor.load()
        fake.changeElsewhere(prompt: "Theirs.")
        editor.firstMessage = "Ready. Go."
        let leaves = await editor.saveForLeaving()
        XCTAssertFalse(leaves, "a conflict let the page leave")

        await editor.save(overwrite: true)

        XCTAssertEqual(editor.saveState, .saved, "the page wouldn't leave")
        XCTAssertEqual(editor.loaded?.firstMessage, "Ready. Go.")
        XCTAssertEqual(fake.patches.count, 1)
    }
}
