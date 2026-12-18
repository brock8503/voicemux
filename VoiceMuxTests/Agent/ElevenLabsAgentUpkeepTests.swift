import XCTest
@testable import VoiceMux

/// At a call's start the agent gets VoiceMux's tools and the check-in opening when, and only when, the reads show
/// they differ; with no key, or on any failure, nothing is written and the call is untouched.
@MainActor
final class ElevenLabsAgentUpkeepTests: XCTestCase {
    private final class Fake {
        var key: String? = "sk_test"
        var toolsInSync = true
        var hasCheckIn = true
        var firstMessage = ElevenLabsCheckInOpening.placeholder
        var saveConflicts = false
        var loadFailure: Error?
        var syncFailure: Error?
        private(set) var calls: [String] = []
        private(set) var greetings: [String] = []
        private(set) var keptBeforeSave: Bool?

        func note(_ call: String) { calls.append(call) }

        var dependencies: ElevenLabsAgentUpkeep.Dependencies {
            ElevenLabsAgentUpkeep.Dependencies(
                apiKey: { [unowned self] in key },
                toolSync: { [unowned self] _, _ in
                    note("readTools")
                    guard !toolsInSync else { return .init(hasCheckIn: hasCheckIn) }
                    return .init(hasCheckIn: hasCheckIn, plan: "update=list_servers") { [unowned self] in
                        note("syncTools")
                        if let syncFailure { throw syncFailure }
                        return .init(hasCheckIn: true)
                    }
                },
                load: { [unowned self] _, _ in
                    note("load")
                    if let loadFailure { throw loadFailure }
                    return ElevenLabsAgentSettings(
                        name: "VoiceMux", prompt: "p", firstMessage: firstMessage, updatedAt: nil, versionID: "v1",
                        toolIDs: []
                    )
                },
                saveFirstMessage: { [unowned self] message, _, _, _ in
                    keptBeforeSave = !greetings.isEmpty
                    note("save \(message)")
                    return !saveConflicts
                },
                keepGreeting: { [unowned self] greeting, _ in greetings.append(greeting) }
            )
        }
    }

    private let fake = Fake()
    private let agentID = "agent_123"

    private func run() async -> ElevenLabsAgentUpkeep.Outcome {
        await ElevenLabsAgentUpkeep(dependencies: fake.dependencies).run(agentID: agentID)
    }

    func testWithNoKeyNothingIsReadOrWritten() async {
        fake.key = nil
        let outcome = await run()
        XCTAssertEqual(outcome, .skipped(why: "noKey"))
        XCTAssertEqual(fake.calls, [])
    }

    func testAnInvalidAgentIDIsSkipped() async {
        let outcome = await ElevenLabsAgentUpkeep(dependencies: fake.dependencies).run(agentID: "")
        XCTAssertEqual(outcome, .skipped(why: "noAgent"))
        XCTAssertEqual(fake.calls, [])
    }

    func testAnAgentInSyncIsOnlyRead() async {
        let outcome = await run()
        XCTAssertEqual(outcome, .inSync)
        XCTAssertEqual(fake.calls, ["readTools", "load"])
    }

    func testToolsThatDifferAreSynced() async {
        fake.toolsInSync = false
        let outcome = await run()
        XCTAssertEqual(outcome, .updated(tools: true, firstMessage: false, replacedText: false))
        XCTAssertEqual(fake.calls, ["readTools", "syncTools", "load"])
    }

    func testAFirstMessageWithTextIsReplacedAndKeptAsTheGreeting() async {
        fake.firstMessage = "  Ready. Which session?\n"
        let outcome = await run()
        XCTAssertEqual(outcome, .updated(tools: false, firstMessage: true, replacedText: true))
        XCTAssertEqual(fake.calls, ["readTools", "load", "save \(ElevenLabsCheckInOpening.placeholder)"])
        XCTAssertEqual(fake.greetings, ["Ready. Which session?"])
        XCTAssertEqual(fake.keptBeforeSave, true, "the greeting is kept before the remote write")
    }

    func testAnEmptyFirstMessageIsSetWithNoGreetingKept() async {
        fake.firstMessage = ""
        fake.toolsInSync = false
        let outcome = await run()
        XCTAssertEqual(outcome, .updated(tools: true, firstMessage: true, replacedText: false))
        XCTAssertEqual(fake.greetings, [])
    }

    func testAnAgentChangedMeanwhileIsLeftAlone() async {
        fake.firstMessage = "Hello"
        fake.saveConflicts = true
        let outcome = await run()
        XCTAssertEqual(outcome, .skipped(why: "changedMeanwhile"))
        XCTAssertEqual(fake.calls.last, "save \(ElevenLabsCheckInOpening.placeholder)")
    }

    func testAReadFailureNamesTheStepAndStatusOnly() async {
        fake.loadFailure = ElevenLabsToolSync.Failure.http(.readAgent, status: 401)
        let outcome = await run()
        XCTAssertEqual(outcome, .skipped(why: "read_agent.401"))
    }

    func testAFailedToolWriteStopsBeforeTheFirstMessage() async {
        fake.toolsInSync = false
        fake.firstMessage = "Hello"
        fake.syncFailure = ElevenLabsToolSync.Failure.network(.attachTools, .notConnectedToInternet)
        let outcome = await run()
        XCTAssertEqual(outcome, .skipped(why: "attach_tools.network"))
        XCTAssertEqual(fake.calls, ["readTools", "syncTools"])
    }

    func testOneRunAtATimeAndNoneWhenOff() async {
        let upkeep = ElevenLabsAgentUpkeep(dependencies: fake.dependencies)
        let first = upkeep.callStarting(agentID: agentID)
        XCTAssertNotNil(first)
        XCTAssertNil(upkeep.callStarting(agentID: agentID), "a second run while the first is under way")
        let outcome = await first?.value
        XCTAssertEqual(outcome, .inSync)
        XCTAssertNotNil(upkeep.callStarting(agentID: agentID), "no run after the first ended")

        let off = ElevenLabsAgentUpkeep(dependencies: fake.dependencies, isEnabled: false)
        XCTAssertNil(off.callStarting(agentID: agentID))
    }
}
