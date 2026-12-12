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

    func testTheActionKeepsTheGreetingAndPutsTheVariableInItsPlace() async {
        let editor = await editor()
        XCTAssertFalse(editor.opensWithCheckIns)

        editor.letCheckInsSpeakFirst(defaults)

        XCTAssertEqual(editor.firstMessage, "{{remux_opening}}")
        XCTAssertTrue(editor.opensWithCheckIns)
        XCTAssertTrue(editor.isEdited, "nothing reaches the agent until Save")
        XCTAssertEqual(ElevenLabsCheckInOpening.greeting(defaults), "Ready.")
    }

    func testTheActionTwiceKeepsTheFirstGreeting() async {
        let editor = await editor()
        editor.letCheckInsSpeakFirst(defaults)
        editor.letCheckInsSpeakFirst(defaults)
        XCTAssertEqual(ElevenLabsCheckInOpening.greeting(defaults), "Ready.")
    }

    /// A start with no check-in waiting sends the kept greeting.
    func testEveryStartSendsTheOpening() async {
        ElevenLabsCheckInOpening.setGreeting("Hi there.")
        let harness = makeRootModelHarness()
        await harness.model.load()
        XCTAssertEqual(harness.model.agentDynamicVariablesForStart()["remux_opening"], "Hi there.")
    }

    func testWithNoGreetingKeptTheOpeningIsEmpty() async {
        let harness = makeRootModelHarness()
        await harness.model.load()
        XCTAssertEqual(harness.model.agentDynamicVariablesForStart()["remux_opening"], "")
    }
}
