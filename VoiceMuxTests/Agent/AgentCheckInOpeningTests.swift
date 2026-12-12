import XCTest
@testable import VoiceMux

/// A check-in speaks first through `{{remux_opening}}`: the prompt editor's action keeps the user's first message as
/// this iPhone's greeting, and every conversation the app starts sends the variable.
@MainActor
final class AgentCheckInOpeningTests: XCTestCase {
    private let suite = "AgentCheckInOpeningTests"
    private lazy var defaults = UserDefaults(suiteName: suite)!

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        UserDefaults.standard.removeObject(forKey: ElevenLabsCheckInOpening.greetingKey)
        super.tearDown()
    }

    private func editor() async -> ElevenLabsPromptEditorModel {
        let keys = InMemoryElevenLabsKeyStore(apiKey: "sk_key")
        let access = ElevenLabsAccess(keyStore: keys, http: FakeElevenLabsAgent())
        let editor = ElevenLabsPromptEditorModel(agentID: "agent_1", access: access) { _ in }
        await editor.load()
        return editor
    }

    func testTheActionPutsTheVariableInPlaceAndSaveKeepsTheGreeting() async {
        let editor = await editor()
        editor.greetingDefaults = defaults
        XCTAssertFalse(editor.opensWithCheckIns)

        editor.letCheckInsSpeakFirst()

        XCTAssertEqual(editor.firstMessage, "{{remux_opening}}")
        XCTAssertTrue(editor.opensWithCheckIns)
        XCTAssertTrue(editor.isEdited, "nothing reaches the agent until Save")
        XCTAssertEqual(ElevenLabsCheckInOpening.greeting(agentID: "agent_1", defaults), "", "nor the greeting")

        await editor.save()

        XCTAssertEqual(editor.saveState, .saved)
        XCTAssertEqual(ElevenLabsCheckInOpening.greeting(agentID: "agent_1", defaults), "Ready.")
        XCTAssertEqual(
            ElevenLabsCheckInOpening.greeting(agentID: "agent_2", defaults), "", "another agent's is its own"
        )
    }

    func testTheActionTwiceStillKeepsTheFirstGreeting() async {
        let editor = await editor()
        editor.greetingDefaults = defaults
        editor.letCheckInsSpeakFirst()
        editor.letCheckInsSpeakFirst()
        await editor.save()
        XCTAssertEqual(ElevenLabsCheckInOpening.greeting(agentID: "agent_1", defaults), "Ready.")
    }

    /// A start with no check-in waiting sends the greeting kept for the agent set up.
    func testEveryStartSendsTheOpening() async {
        let harness = makeRootModelHarness()
        await harness.model.load()
        let agentID = harness.model.agentConfiguration?.agentID ?? ""
        ElevenLabsCheckInOpening.setGreeting("Hi there.", agentID: agentID)
        addTeardownBlock {
            UserDefaults.standard.removeObject(forKey: "\(ElevenLabsCheckInOpening.greetingKey).\(agentID)")
        }
        XCTAssertEqual(harness.model.agentDynamicVariablesForStart()["remux_opening"], "Hi there.")
    }

    func testWithNoGreetingKeptTheOpeningIsEmpty() async {
        let harness = makeRootModelHarness()
        await harness.model.load()
        XCTAssertEqual(harness.model.agentDynamicVariablesForStart()["remux_opening"], "")
    }
}
