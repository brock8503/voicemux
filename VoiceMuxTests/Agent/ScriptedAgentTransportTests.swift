import AVFAudio
import XCTest
@testable import VoiceMux

@MainActor final class ScriptedAgentTransportTests: XCTestCase {
    func testLogRecordsCalls() async throws {
        let transport = ScriptedAgentTransport(script: AgentScript(steps: []))
        XCTAssertEqual(transport.log, [])
        try await transport.start(mode: .text, dynamicVariables: [:])
        try await transport.send(text: "hello")
        try await transport.updateContext("ctx")
        try await transport.setMicMuted(true)
        try await transport.sendToolResult(callID: "c1", reply: .result("{}"))
        try await transport.answerMCPApproval(callID: "m1", approved: false)
        await transport.end()
        XCTAssertEqual(
            transport.log,
            ["start(text)", "send(hello)", "context:ctx", "mic(true)", "toolResult(c1)", "mcpApproval(m1,false)", "end"]
        )
    }

    func testStartEmitsScriptedPhase() async throws {
        let transport = ScriptedAgentTransport(script: .liveOnStart)
        let recorder = EventRecorder(transport.events)
        try await transport.start(mode: .text, dynamicVariables: [:])
        // Read by the time start returns.
        guard case .phase(.live)? = recorder.events.first else { return XCTFail("expected live phase") }
        XCTAssertEqual(recorder.events.count, 1)
        XCTAssertEqual(transport.startCount, 1)
    }

    func testTextTriggerMatchesCaseInsensitiveSubstring() async throws {
        let script = AgentScript(steps: [
            .init(on: .text, match: "hello", emit: [.agent(text: "hi", final: true)])
        ])
        let transport = ScriptedAgentTransport(script: script)
        let recorder = EventRecorder(transport.events)
        try await transport.send(text: "nothing")
        try await transport.send(text: "Well HELLO there")
        XCTAssertEqual(recorder.events.count, 1)
        guard case .transcript(let items)? = recorder.events.first else { return XCTFail("expected transcript") }
        XCTAssertEqual(items.map(\.plainText), ["hi"])
        XCTAssertEqual(transport.sentTexts, ["nothing", "Well HELLO there"])
    }

    func testToolCallDuringConnectingIsDelivered() async throws {
        let transport = ScriptedAgentTransport(script: .fixture("tool-while-connecting"))
        var received: [AgentToolCall] = []
        transport.toolHandler = { call in received.append(call); return .result("{}") }
        try await transport.start(mode: .voice, dynamicVariables: [:])
        XCTAssertEqual(received.map(\.name), ["list_servers"])
    }

    func testContextUpdatesRecorded() async throws {
        let transport = ScriptedAgentTransport(script: .liveOnStart)
        try await transport.updateContext("a")
        try await transport.updateContext("b")
        XCTAssertEqual(transport.contextUpdates, ["a", "b"])
    }

    func testScriptRoundTripsThroughJSON() throws {
        let script = AgentScript(steps: [.init(on: .start, emit: [
            .phase(.ended(reason: "done")), .activity(.thinking), .toolCall(id: "t", name: "n", arguments: .object(["a": .number(1)])),
            .audioLevel(0.5), .mcpApproval(id: "m", name: "n", arguments: .object(["a": .string("b")])), .user(text: "u"), .delay(milliseconds: 20),
            .interruption
        ])])
        let decoded = try JSONDecoder().decode(AgentScript.self, from: JSONEncoder().encode(script))
        XCTAssertEqual(decoded, script)
    }

    func testDelayHoldsBackTheNextEmission() async throws {
        let script = AgentScript(steps: [.init(on: .text, emit: [.delay(milliseconds: 150), .agent(text: "late", final: true)])])
        let transport = ScriptedAgentTransport(script: script)
        try await transport.start(mode: .text, dynamicVariables: [:])
        let clock = ContinuousClock()
        let started = clock.now
        try await transport.send(text: "go")
        XCTAssertGreaterThanOrEqual(clock.now - started, .milliseconds(150))
    }

    func testInterruptionPostsTheStartOfAnAudioInterruption() async throws {
        let center = NotificationCenter()
        var types: [UInt] = []
        let observer = center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) {
            if let type = $0.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt { types.append(type) }
        }
        defer { center.removeObserver(observer) }
        let transport = ScriptedAgentTransport(
            script: AgentScript(steps: [.init(on: .start, emit: [.interruption])]), notificationCenter: center)
        try await transport.start(mode: .voice, dynamicVariables: [:])
        XCTAssertEqual(types, [AVAudioSession.InterruptionType.began.rawValue])
    }

    /// `start` returns once the session has applied what it emitted, however the tasks are ordered: here the
    /// launching task's priority rises mid-launch, after the session's events task was made at the old one, so
    /// a handful of yields would run ahead of it.
    func testTheSessionIsLiveWhenALaunchEscalatedMidwayReturns() async {
        var notLive = 0
        for _ in 0..<200 {
            let (session, transport) = makeSession(script: .liveOnStart)
            let gate = AgentTestGate()
            transport.beforeStart = { await gate.wait() }
            let launch = Task(priority: .background) { () -> AgentPhase in
                await session.launch(mode: .text)
                return session.phase
            }
            _ = await gate.reached()
            let waiter = Task(priority: .high) { await launch.value }
            await Task.yield()
            gate.open()
            if await waiter.value != .live { notLive += 1 }
        }
        XCTAssertEqual(notLive, 0, "launches that returned before the session was live, of 200")
    }
}

/// Reads a transport's events as a session does, keeping each one.
@MainActor private final class EventRecorder {
    private(set) var events: [AgentTransportEvent] = []
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<AgentTransportEvent>) {
        task = Task { [weak self] in
            for await event in stream { self?.events.append(event) }
        }
    }
}
