import AVFAudio
import XCTest
@testable import Remux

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
        var iterator = transport.events.makeAsyncIterator()
        try await transport.start(mode: .text, dynamicVariables: [:])
        guard case .phase(.live)? = await iterator.next() else { return XCTFail("expected live phase") }
        XCTAssertEqual(transport.startCount, 1)
    }

    func testTextTriggerMatchesCaseInsensitiveSubstring() async throws {
        let script = AgentScript(steps: [
            .init(on: .text, match: "hello", emit: [.agent(text: "hi", final: true)])
        ])
        let transport = ScriptedAgentTransport(script: script)
        var iterator = transport.events.makeAsyncIterator()
        try await transport.send(text: "nothing")
        try await transport.send(text: "Well HELLO there")
        guard case .transcript(let items)? = await iterator.next() else { return XCTFail("expected transcript") }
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
            .audioLevel(0.5), .mcpApproval(id: "m", name: "n", arguments: .object(["a": .string("b")]), server: "mac-mini"), .user(text: "u"), .delay(milliseconds: 20),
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
}
