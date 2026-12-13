import XCTest
@testable import VoiceMux

/// A typed message the agent never answers (the provider stalled mid-reply) shows as unanswered after
/// `AgentReplyWatchdog.limit`, with the text to try again; any answer, or a tool call, means it wasn't stuck.
@MainActor
final class AgentReplyWatchdogTests: XCTestCase {
    private let clock = CheckInTestClock()

    private static let script = AgentScript(steps: [
        .init(on: .start, emit: [.phase(.live)]),
        .init(on: .text, match: "silent", emit: [.activity(.thinking)]),
        .init(on: .text, match: "hello", emit: [.agent(text: "Hi.", final: true)]),
        .init(on: .text, match: "tool", emit: [
            .toolCall(id: "t1", name: "list_servers", arguments: .object([:]))
        ])
    ])

    private struct Setup {
        let session: AgentSession
        let watchdog: AgentReplyWatchdog
        let transport: ScriptedAgentTransport
    }

    private func make() async -> Setup {
        let (session, transport) = makeSession(script: Self.script)
        let watchdog = AgentReplyWatchdog(session: session, sleep: { [clock] in await clock.sleep($0) })
        await launchLive(session)
        return Setup(session: session, watchdog: watchdog, transport: transport)
    }

    func testAMessageNeverAnsweredIsUnansweredAfterTheLimit() async {
        let setup = await make()
        let (session, watchdog) = (setup.session, setup.watchdog)
        await session.send("silent")
        await clock.advance(AgentReplyWatchdog.limit - 1)
        XCTAssertNil(watchdog.unanswered)
        await clock.advance(1)
        XCTAssertEqual(watchdog.unanswered, "silent")
    }

    func testAnAnswerIsNotUnanswered() async {
        let setup = await make()
        let (session, watchdog) = (setup.session, setup.watchdog)
        await session.send("hello")
        _ = await agentWaitUntil { session.transcript.count == 2 }
        await clock.advance(AgentReplyWatchdog.limit * 2)
        XCTAssertNil(watchdog.unanswered)
    }

    func testAToolCallIsAnAnswerUntilItFinishes() async {
        let setup = await make()
        let (session, watchdog) = (setup.session, setup.watchdog)
        let gate = AgentTestGate()
        session.toolHandler = { _ in await gate.wait(); return .result("[]") }
        let sending = Task { await session.send("tool") }
        _ = await gate.reached()
        await clock.advance(AgentReplyWatchdog.limit * 2)
        XCTAssertNil(watchdog.unanswered, "a running tool counted as no answer")

        gate.open()
        await sending.value
        _ = await agentWaitUntil { session.toolRecord("t1")?.status == .done }
        await clock.advance(AgentReplyWatchdog.limit)
        XCTAssertEqual(watchdog.unanswered, "tool", "no answer after the tool finished")
    }

    func testTryAgainSendsTheMessageAgainAndClearsIt() async {
        let setup = await make()
        let (session, watchdog, transport) = (setup.session, setup.watchdog, setup.transport)
        await session.send("silent")
        await clock.advance(AgentReplyWatchdog.limit)
        XCTAssertEqual(watchdog.unanswered, "silent")

        await watchdog.tryAgain()

        XCTAssertNil(watchdog.unanswered)
        XCTAssertEqual(transport.sentTexts, ["silent", "silent"])
    }

    func testTheConversationEndingClearsIt() async {
        let setup = await make()
        let (session, watchdog) = (setup.session, setup.watchdog)
        await session.send("silent")
        await clock.advance(AgentReplyWatchdog.limit)
        await session.end()
        XCTAssertNil(watchdog.unanswered)
    }
}
