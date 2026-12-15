import XCTest
@testable import VoiceMux

/// Leaving the Agent Prompt page: Back saves the edit first and stays for a conflict or an error.
@MainActor
final class ElevenLabsPromptLeavingTests: XCTestCase {
    private var copied: [String] = []

    private func loaded(_ fake: FakeElevenLabsAgent) async -> ElevenLabsPromptEditorModel {
        let access = ElevenLabsAccess(keyStore: InMemoryElevenLabsKeyStore(apiKey: "sk_key"), http: fake)
        let editor = ElevenLabsPromptEditorModel(agentID: "agent_1", access: access) { [unowned self] in
            copied.append($0)
        }
        await editor.load()
        return editor
    }

    func testWithNothingEditedLeavingSendsNothing() async {
        let fake = FakeElevenLabsAgent()
        let editor = await loaded(fake)
        let reads = fake.requests.count
        let leaves = await editor.saveForLeaving()
        XCTAssertTrue(leaves)
        XCTAssertEqual(fake.requests.count, reads, "leaving unedited sent a request")
    }

    func testAnEditIsSavedAsThePageIsLeft() async {
        let fake = FakeElevenLabsAgent()
        let editor = await loaded(fake)
        editor.firstMessage = "Which session?"
        let leaves = await editor.saveForLeaving()
        XCTAssertTrue(leaves)
        XCTAssertEqual(editor.saveState, .saved)
        XCTAssertEqual(editor.loaded?.firstMessage, "Which session?")
        XCTAssertEqual(fake.patches.count, 1)
    }

    func testAConflictKeepsThePageAndTheEditAndLeavingAgainSendsNothing() async {
        let fake = FakeElevenLabsAgent()
        let editor = await loaded(fake)
        fake.changeElsewhere(prompt: "Theirs.")
        editor.prompt = "Mine."
        let leaves = await editor.saveForLeaving()
        XCTAssertFalse(leaves)
        guard case .conflict = editor.saveState else { return XCTFail("\(editor.saveState)") }
        XCTAssertEqual(editor.prompt, "Mine.")
        let sent = fake.requests.count
        let leavesAgain = await editor.saveForLeaving()
        XCTAssertFalse(leavesAgain, "a second Back during a conflict left without asking")
        XCTAssertEqual(fake.requests.count, sent, "a second Back during a conflict saved over theirs")
        XCTAssertTrue(copied.isEmpty)
    }

    func testAFailedSaveKeepsThePageAndTheEdit() async {
        let fake = FakeElevenLabsAgent()
        let editor = await loaded(fake)
        fake.failPatch = 503
        editor.prompt = "Mine."
        let leaves = await editor.saveForLeaving()
        XCTAssertFalse(leaves)
        guard case .failed = editor.saveState else { return XCTFail("\(editor.saveState)") }
        XCTAssertEqual(editor.prompt, "Mine.")
        XCTAssertTrue(editor.isEdited)
    }

    func testDiscardingCopiesThePromptAndGoesBackToTheAgentAsLoaded() async {
        let fake = FakeElevenLabsAgent()
        let editor = await loaded(fake)
        fake.changeElsewhere(prompt: "Theirs.")
        editor.prompt = "Mine."
        _ = await editor.saveForLeaving()
        let patches = fake.patches.count
        editor.discardForLeaving()
        XCTAssertEqual(copied, ["Mine."])
        XCTAssertEqual(editor.prompt, "Be brief.")
        XCTAssertEqual(editor.saveState, .idle)
        XCTAssertFalse(editor.isEdited)
        XCTAssertEqual(fake.patches.count, patches, "discarding wrote to the agent")
    }
}
