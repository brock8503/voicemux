import XCTest
@testable import VoiceMux

@MainActor
final class ElevenLabsPromptEditorModelTests: XCTestCase {
    private var copied: [String] = []

    private func model(
        _ fake: FakeElevenLabsAgent, key: String? = "sk_key", agentID: String = "agent_1"
    ) -> ElevenLabsPromptEditorModel {
        let access = ElevenLabsAccess(keyStore: InMemoryElevenLabsKeyStore(apiKey: key), http: fake)
        return ElevenLabsPromptEditorModel(agentID: agentID, access: access) { [unowned self] in copied.append($0) }
    }

    private func logText(_ body: () async -> Void) async -> String {
        let store = VoiceMuxLogger.shared.store
        store.clear()
        await body()
        store.flush()
        return store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
    }

    func testLoadFillsTheFieldsAndIsNotAnEdit() async {
        let editor = model(FakeElevenLabsAgent())
        await editor.load()
        XCTAssertEqual(editor.phase, .ready)
        XCTAssertEqual(editor.prompt, "Be brief.")
        XCTAssertEqual(editor.firstMessage, "Ready.")
        XCTAssertFalse(editor.isEdited)
    }

    func testAnEditSavesAndBecomesTheBaseline() async {
        let fake = FakeElevenLabsAgent()
        let editor = model(fake)
        await editor.load()
        editor.firstMessage = "Which session?"
        XCTAssertTrue(editor.isEdited)
        await editor.save()
        XCTAssertEqual(editor.saveState, .saved)
        XCTAssertFalse(editor.isEdited)
        XCTAssertEqual(editor.loaded?.firstMessage, "Which session?")
        editor.firstMessage = "Which one?"
        XCTAssertEqual(editor.saveState, .idle, "an edit after a save drops Saved")
        await editor.save()
        XCTAssertEqual(editor.saveState, .saved, "the app's own save isn't a conflict")
    }

    func testRevertGoesBackToTheAgentAsLoaded() async {
        let editor = model(FakeElevenLabsAgent())
        await editor.load()
        editor.prompt = "Mine."
        editor.revert()
        XCTAssertEqual(editor.prompt, "Be brief.")
        XCTAssertFalse(editor.isEdited)
    }

    func testAConflictKeepsTheEditUntilTheirsIsLoadedThenCopiesIt() async {
        let fake = FakeElevenLabsAgent()
        let editor = model(fake)
        await editor.load()
        fake.changeElsewhere(prompt: "Theirs.")
        editor.prompt = "Mine."
        await editor.save()
        guard case .conflict(let current) = editor.saveState else { return XCTFail("\(editor.saveState)") }
        XCTAssertEqual(current.prompt, "Theirs.")
        XCTAssertEqual(editor.prompt, "Mine.")
        editor.loadTheirs()
        XCTAssertEqual(copied, ["Mine."])
        XCTAssertEqual(editor.prompt, "Theirs.")
        XCTAssertEqual(editor.saveState, .idle)
        XCTAssertFalse(editor.isEdited)
    }

    func testSaveMineAnywayOverwrites() async {
        let fake = FakeElevenLabsAgent()
        let editor = model(fake)
        await editor.load()
        fake.changeElsewhere(prompt: "Theirs.")
        editor.prompt = "Mine."
        await editor.save()
        await editor.save(overwrite: true)
        XCTAssertEqual(editor.saveState, .saved)
        XCTAssertEqual(editor.loaded?.prompt, "Mine.")
    }

    func testARefusedSaveSaysTheKeyMayLackThePermissionAndKeepsTheEdit() async {
        let fake = FakeElevenLabsAgent()
        let editor = model(fake)
        await editor.load()
        fake.failPatch = 403
        editor.prompt = "Mine."
        await editor.save()
        guard case .failed(let message) = editor.saveState else { return XCTFail("\(editor.saveState)") }
        XCTAssertTrue(message.contains("HTTP 403"), message)
        XCTAssertTrue(message.contains("may not be allowed to write agents"), message)
        XCTAssertEqual(editor.prompt, "Mine.")
        XCTAssertTrue(editor.isEdited)
    }

    func testNoKeySaysToSaveOneAndSendsNothing() async {
        let fake = FakeElevenLabsAgent()
        let editor = model(fake, key: nil)
        await editor.load()
        XCTAssertEqual(editor.phase, .loadFailed("Save an API key first."))
        XCTAssertTrue(fake.requests.isEmpty)
    }

    func testTheLogHasEventsStepsAndStatusesButNoTextKeyOrAgent() async {
        let fake = FakeElevenLabsAgent(prompt: "PROMPTSECRET-1", firstMessage: "FIRSTSECRET-2")
        let editor = model(fake, key: "sk_KEYSECRET-3", agentID: "agent_IDSECRET4")
        let log = await logText {
            await editor.load()
            editor.prompt = "PROMPTSECRET-5"
            editor.firstMessage = "FIRSTSECRET-6"
            await editor.save()
            fake.changeElsewhere(prompt: "PROMPTSECRET-7")
            editor.prompt = "PROMPTSECRET-8"
            await editor.save()
            editor.loadTheirs()
            fake.failPatch = 403
            editor.prompt = "PROMPTSECRET-9"
            await editor.save()
        }
        for event in ["agent.config.loaded", "agent.config.saved", "fields=first_message,prompt",
                      "agent.config.conflict", "agent.config.failed", "step=save_agent", "status=403"] {
            XCTAssertTrue(log.contains(event), "no \(event) in \(log)")
        }
        for secret in ["SECRET", "sk_"] {
            XCTAssertFalse(log.contains(secret), "\(secret) reached the log: \(log)")
        }
    }
}
