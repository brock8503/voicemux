import Combine
import XCTest
@testable import VoiceMux

/// The Voice step's state: its pages, what it saves, when the API key goes, the checklist's checks and its logs.
@MainActor
final class VoiceSetupStepTests: XCTestCase {
    private let id = "agent_01jxstepTest"
    private let key = "sk_step_test_key_42"
    private var stored: AgentConfiguration?
    private var saves: [(AgentConfiguration, AgentSecretEdit)] = []
    private var saveError: (any Error)?
    private var api = StubAPI()
    private let pasteboard = StubPasteboard()
    private let callUpdates = PassthroughSubject<VoiceSetupCall.Update, Never>()

    private func makeStep() -> VoiceSetupStep {
        VoiceSetupStep(dependencies: .init(
            configuration: { self.stored },
            save: { configuration, secret in
                if let error = self.saveError { throw error }
                self.saves.append((configuration, secret))
                self.stored = configuration
            },
            makeSync: { [api] _ in
                ElevenLabsToolSync(http: api, desired: [Self.tool("list_servers")], catalogNames: ["list_servers"])
            },
            makeCall: { [callUpdates] in
                VoiceSetupCall(updates: callUpdates.eraseToAnyPublisher(), launch: {}, end: {})
            },
            pasteboard: { [pasteboard] in pasteboard },
            fullControl: false
        ))
    }

    // MARK: The step

    func testItsPagesNameAndSummary() {
        let step = makeStep()
        XCTAssertEqual(step.id, .voice)
        XCTAssertEqual(step.title, "Voice")
        XCTAssertEqual(step.settingsRowTitle, "Set up voice…")
        XCTAssertTrue(step.canSkip)
        XCTAssertEqual(step.pageCount(in: .full), 1)
        XCTAssertEqual(step.pageCount(in: .focused), 3)
        XCTAssertEqual(step.doneSummary(), "Voice with ElevenLabs")
    }

    func testTheBadgeSaysNotSetUpUntilAnAgentIsSaved() {
        let step = makeStep()
        XCTAssertEqual(step.settingsBadge, "not set up")
        stored = AgentConfiguration(agentID: "  ", tokenEndpoint: nil, voiceEnabled: true)
        XCTAssertEqual(step.settingsBadge, "not set up")
        stored = AgentConfiguration(agentID: id, tokenEndpoint: nil, voiceEnabled: true)
        XCTAssertNil(step.settingsBadge)
    }

    func testARunStartsFromTheSavedAgent() {
        let endpoint = URL(string: "https://token.example")
        stored = AgentConfiguration(agentID: id, tokenEndpoint: endpoint, voiceEnabled: true)
        let step = makeStep()
        XCTAssertEqual(step.agentIDText, id)
        XCTAssertEqual(step.tokenEndpointText, "https://token.example")
        XCTAssertTrue(step.showsPrivateAgent)
        XCTAssertEqual(step.appSecretText, "", "the secret is never read into a field")
    }

    func testContinueNeedsAnAgentIDAndAnHTTPSEndpointIfAny() {
        let step = makeStep()
        XCTAssertFalse(step.canSave)
        step.agentIDText = "hello"
        XCTAssertFalse(step.canSave)
        step.agentIDText = " \(id) "
        XCTAssertTrue(step.canSave)
        step.showsPrivateAgent = true
        step.tokenEndpointText = "http://token.example"
        XCTAssertFalse(step.canSave)
        step.tokenEndpointText = "https://token.example"
        XCTAssertTrue(step.canSave)
    }

    /// With Private agent switched off, a token endpoint and secret typed before are left out: a bad endpoint no
    /// longer holds up Continue, and the save carries neither.
    func testAPrivateAgentSwitchedOffSavesNoEndpointOrSecret() async {
        let step = makeStep()
        step.agentIDText = id
        step.showsPrivateAgent = true
        step.tokenEndpointText = "http://token.example"
        step.appSecretText = "app-secret"
        XCTAssertFalse(step.canSave)

        step.showsPrivateAgent = false
        XCTAssertTrue(step.canSave)
        let saved = await step.saveConfiguration()

        XCTAssertTrue(saved)
        XCTAssertNil(saves.last?.0.tokenEndpoint)
        XCTAssertEqual(saves.last?.1, .keep)
    }

    // MARK: Saving

    func testASaveKeepsWhatOnlySettingsSetsAndTheStoredSecret() async {
        stored = AgentConfiguration(
            agentID: "agent_old", tokenEndpoint: nil, voiceEnabled: false, hostServerName: "mini"
        )
        let step = makeStep()
        step.agentIDText = id

        let saved = await step.saveConfiguration()

        XCTAssertTrue(saved)
        XCTAssertEqual(saves.count, 1)
        XCTAssertEqual(saves[0].0, AgentConfiguration(
            agentID: id, tokenEndpoint: nil, voiceEnabled: false, hostServerName: "mini"
        ))
        XCTAssertEqual(saves[0].1, .keep)
    }

    func testATypedSecretIsSetOnceAndNotKept() async {
        let step = makeStep()
        step.agentIDText = id
        step.showsPrivateAgent = true
        step.tokenEndpointText = "https://token.example"
        step.appSecretText = "app-secret"

        await step.saveConfiguration()

        XCTAssertEqual(saves.last?.0.tokenEndpoint, URL(string: "https://token.example"))
        XCTAssertEqual(saves.last?.0.voiceEnabled, true)
        XCTAssertEqual(saves.last?.1, .set("app-secret"))
        XCTAssertEqual(step.appSecretText, "")
    }

    func testAFailedSaveSaysSoAndDoesntFinish() async {
        saveError = NSError(domain: "keychain", code: -25_300)
        let step = makeStep()
        step.agentIDText = id

        let saved = await step.saveConfiguration()

        XCTAssertFalse(saved)
        XCTAssertNotNil(step.saveError)
    }

    // MARK: The key

    func testThePlanShowsFirstAndTheKeyGoesOnceApplied() async throws {
        let step = makeStep()
        step.agentIDText = id
        step.apiKey = key

        step.planSync()
        try await waitFor { if case .planned = step.syncState { true } else { false } }
        XCTAssertEqual(api.writes, 0, "planning writes nothing")
        XCTAssertEqual(step.apiKey, key, "the key waits for Apply")
        guard case .planned(let plan) = step.syncState else { return XCTFail("no plan") }
        XCTAssertEqual(plan.agentName, "My agent")
        XCTAssertEqual(plan.create, ["list_servers"])
        XCTAssertFalse(step.isRowDone(4))

        step.applySync()
        try await waitFor { if case .synced = step.syncState { true } else { false } }
        XCTAssertEqual(step.syncState, .synced(.init(created: 1, updated: 0, attached: 1, detached: 0)))
        XCTAssertEqual(step.apiKey, "")
        XCTAssertTrue(step.isRowDone(4))
        XCTAssertGreaterThan(api.writes, 0)
    }

    func testAFailedSyncSaysWhyAndForgetsTheKey() async throws {
        api.status = 401
        let step = makeStep()
        step.agentIDText = id
        step.apiKey = key

        step.planSync()
        try await waitFor { if case .failed = step.syncState { true } else { false } }

        guard case .failed(let message) = step.syncState else { return XCTFail("didn't fail") }
        XCTAssertTrue(message.contains("ElevenLabs refused the API key"), message)
        XCTAssertFalse(message.contains(key))
        XCTAssertEqual(step.apiKey, "")
        XCTAssertFalse(step.isRowDone(4))
    }

    func testGoingToTheBackgroundDropsTheKeyAndAnUnappliedPlan() async throws {
        let step = makeStep()
        step.agentIDText = id
        step.apiKey = key
        step.planSync()
        try await waitFor { if case .planned = step.syncState { true } else { false } }

        step.appLeft()

        XCTAssertEqual(step.apiKey, "")
        XCTAssertEqual(step.syncState, .idle)
        XCTAssertFalse(step.canPlanSync, "a new key is needed")
    }

    /// The shell ends the step when it is skipped, done or the wizard closes: each ends the call and drops the key.
    func testEndingTheStepHangsUpAndDropsTheKey() async throws {
        for end in [{ (step: VoiceSetupStep) in step.stepConcluded(.skipped) }, { $0.stepConcluded(.done) },
                    { $0.wizardClosed() }] {
            let step = makeStep()
            step.agentIDText = id
            step.apiKey = key
            step.startCall()
            try await waitFor { step.call.state == .connecting }
            callUpdates.send(.init(phase: .connecting, agentLines: 0))

            end(step)

            XCTAssertEqual(step.apiKey, "")
            XCTAssertEqual(step.call.state, .ended)
        }
    }

    func testThePagesGoingDropsTheKey() {
        let step = makeStep()
        step.apiKey = key
        step.pagesGone()
        XCTAssertEqual(step.apiKey, "")
    }

    // MARK: The clipboard and the checklist

    func testAnIDCopiedWhileAwayFillsTheFieldAndChecksTheFirstThreeRows() {
        let step = makeStep()
        XCTAssertFalse(step.isRowDone(1))
        step.appLeft()
        pasteboard.copy("\(id)\n")
        step.appReturned()

        XCTAssertEqual(step.agentIDText, id)
        XCTAssertTrue(step.isRowDone(1) && step.isRowDone(2) && step.isRowDone(3))
        XCTAssertFalse(step.isRowDone(5))
    }

    func testAnIDAlreadyInTheFieldIsntReplaced() {
        let step = makeStep()
        step.agentIDText = id
        step.appLeft()
        pasteboard.copy("agent_other")
        step.appReturned()
        XCTAssertEqual(step.agentIDText, id)
        XCTAssertEqual(pasteboard.reads, 0)
    }

    func testRowFiveIsCheckedOnceTheTestCallHearsTheAgent() async throws {
        let step = makeStep()
        step.agentIDText = id
        step.startCall()
        try await waitFor { step.call.state == .connecting }
        XCTAssertEqual(saves.count, 1, "the call saves first")
        callUpdates.send(.init(phase: .connecting, agentLines: 0))
        callUpdates.send(.init(phase: .live, agentLines: 1))
        XCTAssertTrue(step.isRowDone(5))
    }

    // MARK: Logs

    func testTheLogsCarryNoAgentIDKeyOrAgentName() async throws {
        let step = makeStep()
        step.appLeft()
        pasteboard.copy(id)
        step.appReturned()
        step.apiKey = key
        step.planSync()
        try await waitFor { if case .planned = step.syncState { true } else { false } }
        step.applySync()
        try await waitFor { if case .synced = step.syncState { true } else { false } }
        await step.saveConfiguration()
        api.status = 401
        step.apiKey = key
        step.planSync()
        try await waitFor { if case .failed = step.syncState { true } else { false } }

        VoiceMuxLog.flush()
        let lines = VoiceMuxLogger.shared.store.files()
            .map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }
            .joined(separator: "\n")
            .split(separator: "\n")
            .filter { $0.contains("setup.voice") }
        XCTAssertTrue(lines.contains { $0.contains("setup.voice.clipboard") }, "no clipboard line")
        XCTAssertTrue(lines.contains { $0.contains("setup.voice.sync.failed") }, "no failure line")
        for line in lines {
            XCTAssertFalse(line.contains(id), String(line))
            XCTAssertFalse(line.contains(key), String(line))
            XCTAssertFalse(line.contains("My agent"), String(line))
            XCTAssertFalse(line.contains("list_servers"), String(line))
        }
    }

    // MARK: Helpers

    private func waitFor(_ condition: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line)
        async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), "timed out", file: file, line: line)
    }

    fileprivate static func tool(_ name: String) -> [String: JSONValue] {
        ["type": .string("client"), "name": .string(name), "description": .string("d")]
    }
}

/// An agent named "My agent" with no tools, or a server answering every request with `status`.
private final class StubAPI: ElevenLabsToolSync.HTTP, @unchecked Sendable {
    private let lock = NSLock()
    private var _status = 200
    private var _writes = 0
    var status: Int {
        get { lock.withLock { _status } }
        set { lock.withLock { _status = newValue } }
    }
    var writes: Int { lock.withLock { _writes } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let method = request.httpMethod ?? "GET"
        let status = lock.withLock {
            if method != "GET" { _writes += 1 }
            return _status
        }
        let body: JSONValue
        switch (method, url.path) {
        case ("GET", "/v1/convai/tools"):
            body = .object(["tools": .array([]), "has_more": .bool(false)])
        case ("GET", _):
            body = .object([
                "name": .string("My agent"),
                "conversation_config": .object(["agent": .object(["prompt": .object(["tool_ids": .array([])])])]),
            ])
        case ("POST", _):
            body = .object(["id": .string("tool_1")])
        default:
            body = .object([:])
        }
        return (body.jsonData, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@MainActor
private final class StubPasteboard: VoiceSetupPasteboard {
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
}
