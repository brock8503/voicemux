import Combine
import XCTest
@testable import VoiceMux

/// The Voice step's test call over the agent session's phase and transcript, which the tests feed by hand.
@MainActor
final class VoiceSetupCallTests: XCTestCase {
    private var updates = PassthroughSubject<VoiceSetupCall.Update, Never>()
    private var launches = 0
    private var ends = 0
    private let gate = LimitGate()
    private var limit: CheckedContinuation<Void, Never>? { gate.continuation }

    private func makeCall() -> VoiceSetupCall {
        VoiceSetupCall(
            updates: updates.eraseToAnyPublisher(),
            launch: { self.launches += 1 },
            end: { self.ends += 1 },
            sleep: { [gate] _ in await withCheckedContinuation { gate.continuation = $0 } }
        )
    }

    private func send(_ phase: AgentPhase, lines: Int = 0) {
        updates.send(.init(phase: phase, agentLines: lines))
    }

    func testTheCallPassesOnceTheAgentSpeaks() async {
        let call = makeCall()
        call.start()
        await Task.yield()
        XCTAssertEqual(launches, 1)
        XCTAssertEqual(call.state, .connecting)

        send(.connecting)
        send(.live)
        XCTAssertEqual(call.state, .live)
        XCTAssertFalse(call.heard)

        send(.live, lines: 1)
        XCTAssertTrue(call.heard)
        XCTAssertEqual(call.state, .live, "it stays on until hung up")

        call.hangUp()
        await Task.yield()
        XCTAssertEqual(call.state, .ended)
        XCTAssertEqual(ends, 1)
        XCTAssertTrue(call.heard)
    }

    /// A text conversation it carries on, or the last call, may have agent lines already: only new ones count.
    func testLinesFromBeforeTheCallDontCount() {
        let call = makeCall()
        send(.live, lines: 3)
        call.start()
        send(.connecting, lines: 3)
        send(.live, lines: 3)
        XCTAssertFalse(call.heard)
        send(.live, lines: 4)
        XCTAssertTrue(call.heard)
    }

    /// The last conversation's end, still the session's phase as the call starts, doesn't end the new call.
    func testTheLastConversationsEndDoesntEndANewCall() {
        let call = makeCall()
        call.start()
        send(.ended(reason: nil))
        XCTAssertEqual(call.state, .connecting)
        send(.connecting)
        send(.ended(reason: "gone"))
        XCTAssertEqual(call.state, .ended)
    }

    func testAFailureShowsTheSessionsMessage() {
        let call = makeCall()
        call.start()
        send(.connecting)
        send(.failed(message: "No agent is set up."))
        XCTAssertEqual(call.state, .failed("No agent is set up."))
        XCTAssertFalse(call.heard)

        call.start()
        XCTAssertEqual(call.state, .connecting, "a failed call can be tried again")
    }

    func testTheCallEndsItselfAfterTheLiveLimit() async {
        let call = makeCall()
        call.start()
        send(.connecting)
        send(.live)
        for _ in 0..<5 where limit == nil { await Task.yield() }
        XCTAssertNotNil(limit, "the limit is waiting")

        limit?.resume()
        for _ in 0..<5 where call.state != .ended { await Task.yield() }
        XCTAssertEqual(call.state, .ended)
        for _ in 0..<5 where ends == 0 { await Task.yield() }
        XCTAssertEqual(ends, 1)
    }

    func testStartingTwiceLaunchesOnceAndHangingUpWithNoCallDoesNothing() async {
        let call = makeCall()
        call.hangUp()
        call.start()
        call.start()
        await Task.yield()
        await Task.yield()
        XCTAssertEqual(launches, 1)
        XCTAssertEqual(ends, 0)
    }

    func testOnlyTheAgentsFinalLinesCount() {
        let transcript: [AgentTranscriptItem] = [
            .user(id: "u", text: "hi"),
            .agent(id: "a1", text: "Hel", isFinal: false),
            .agent(id: "a2", text: "Hello!", isFinal: true),
        ]
        XCTAssertEqual(VoiceSetupCall.finalAgentLines(transcript), 1)
    }
}

/// Holds the live limit's sleep until a test lets it end.
private final class LimitGate: @unchecked Sendable {
    private let lock = NSLock()
    private var held: CheckedContinuation<Void, Never>?

    var continuation: CheckedContinuation<Void, Never>? {
        get { lock.withLock { held } }
        set { lock.withLock { held = newValue } }
    }
}
