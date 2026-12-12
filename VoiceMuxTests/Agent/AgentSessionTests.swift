import Combine
import XCTest
@testable import VoiceMux

@MainActor final class AgentSessionTests: XCTestCase {
    func testLaunchGoesLiveAndDocks() async {
        let (session, transport) = makeSession(script: .liveOnStart)
        await session.launch(mode: .text)
        let wentLive = await agentWaitUntil { session.phase == .live }
        XCTAssertTrue(wentLive, "\(session.phase)")
        XCTAssertEqual(session.presentation, .docked)
        XCTAssertEqual(transport.startCount, 1)
    }

    func testDoubleLaunchStartsOnce() async {
        let (session, transport) = makeSession(script: .liveOnStart)
        let gate = AgentTestGate()
        transport.beforeStart = { await gate.wait() }
        let first = Task { await session.launch(mode: .text) }
        let reached = await gate.reached()
        XCTAssertTrue(reached)
        // The first launch is mid-start; the second must join it rather than start again.
        await session.launch(mode: .text)
        XCTAssertEqual(session.phase, .connecting)
        gate.open()
        await first.value
        XCTAssertEqual(transport.startCount, 1)
        let wentLive = await agentWaitUntil { session.phase == .live }
        XCTAssertTrue(wentLive, "\(session.phase)")
    }

    func testEndWhileLaunchAwaitsOldTransportEndCancelsLaunch() async {
        let old = ScriptedAgentTransport(script: .liveOnStart)
        let new = ScriptedAgentTransport(script: .liveOnStart)
        var transports = [old, new]
        let session = AgentSession(transportFactory: { transports.removeFirst() }, contextProvider: { [:] })
        await session.launch(mode: .text)
        let gate = AgentTestGate()
        old.beforeEnd = { await gate.wait() }

        let relaunch = Task { await session.launch(mode: .voice) }
        let reached = await gate.reached()
        XCTAssertTrue(reached)
        await session.end(reason: "Stopped")
        XCTAssertEqual(session.phase, .ended(reason: "Stopped"))
        gate.open()
        await relaunch.value

        XCTAssertEqual(new.startCount, 0)
        XCTAssertEqual(transports.count, 1, "the cancelled launch made no transport")
        XCTAssertEqual(session.phase, .ended(reason: "Stopped"))
        XCTAssertNil(session.mode)
    }

    func testOverlappingLaunchesLeaveOneLiveTransport() async {
        let old = ScriptedAgentTransport(script: .liveOnStart)
        let second = ScriptedAgentTransport(script: .liveOnStart)
        let third = ScriptedAgentTransport(script: .liveOnStart)
        var created: [ScriptedAgentTransport] = []
        var transports = [old, second, third]
        let session = AgentSession(
            transportFactory: {
                let transport = transports.removeFirst()
                created.append(transport)
                return transport
            },
            contextProvider: { [:] })
        await session.launch(mode: .text)
        let gate = AgentTestGate()
        old.beforeEnd = { await gate.wait() }

        let voice = Task { await session.launch(mode: .voice) }
        let reached = await gate.reached()
        XCTAssertTrue(reached)
        await session.launch(mode: .text)
        gate.open()
        await voice.value

        XCTAssertTrue(created.map(ObjectIdentifier.init) == [ObjectIdentifier(old), ObjectIdentifier(second)])
        XCTAssertEqual(old.endCount, 1)
        XCTAssertEqual(second.startCount, 1)
        XCTAssertEqual(second.endCount, 0)
        XCTAssertEqual(third.startCount, 0)
        let wentLive = await agentWaitUntil { session.phase == .live }
        XCTAssertTrue(wentLive, "\(session.phase)")
        XCTAssertEqual(session.mode, .text)
        await session.end()
        XCTAssertEqual(second.endCount, 1)
    }

    func testEndFailsToolsAwaitingApproval() async {
        let (session, transport) = makeSession(script: .toolOnText(name: "close_window"))
        session.toolHandler = { _ in .pending }
        await launchLive(session)
        await session.send("go")
        _ = await agentWaitUntil { session.toolRecord("t1")?.status == .awaitingApproval }
        XCTAssertEqual(session.toolRecord("t1")?.status, .awaitingApproval)

        await session.end()

        XCTAssertEqual(session.toolRecord("t1")?.status, .failed("The conversation has ended."))
        await session.resolvePendingTool(callID: "t1", reply: .result("closed"))
        XCTAssertEqual(session.toolRecord("t1")?.status, .failed("The conversation has ended."))
        XCTAssertEqual(transport.sentToolResults, [])
    }

    // MARK: MCP approvals

    /// A conversation that goes live and, on "go", has the host server hold `host_run` call t9 and the app
    /// receive client call t9.
    private static let mcpAndClientT9 = AgentScript(steps: [
        .init(on: .start, emit: [.phase(.live)]),
        .init(on: .text, match: "go", emit: [
            .mcpApproval(id: "t9", name: "host_run", arguments: .object(["target": .string("work:1"), "command": .string("make deploy")])),
            .toolCall(id: "t9", name: "close_window", arguments: .object(["window": .string("2")])),
        ]),
    ])

    func testMCPApprovalIsRecordedAndHandedOverUnderItsOwnID() async {
        let (session, _) = makeSession(script: Self.mcpAndClientT9)
        session.toolHandler = { _ in .pending }
        var handed: [AgentApprovalRequest] = []
        session.mcpApprovalHandler = { handed.append($0) }
        session.hostServerName = { " mac-mini " }
        await launchLive(session)
        await session.send("go")

        _ = await agentWaitUntil { session.toolRecord("mcp:t9")?.status == .awaitingApproval }
        XCTAssertEqual(session.toolRecord("mcp:t9")?.status, .awaitingApproval)
        XCTAssertEqual(session.toolRecord("mcp:t9")?.name, "host_run")
        XCTAssertEqual(session.toolRecord("t9")?.name, "close_window", "the client call keeps its own record")
        XCTAssertEqual(handed.map(\.id), ["mcp:t9"])
        XCTAssertEqual(handed.first?.call.id, "t9")
        XCTAssertEqual(handed.first?.isMCP, true)
        XCTAssertEqual(handed.first?.conversation, session.conversation)
        XCTAssertEqual(handed.first?.hostServer, "mac-mini", "the name from Settings, trimmed")
        XCTAssertEqual(handed.first?.hostTarget, "work:1")
    }

    func testMCPApprovalWithoutAHostServerNameNamesNoServer() async {
        let (session, _) = makeSession(script: Self.mcpAndClientT9)
        session.toolHandler = { _ in .pending }
        var handed: [AgentApprovalRequest] = []
        session.mcpApprovalHandler = { handed.append($0) }
        session.hostServerName = { "  " }
        await launchLive(session)
        await session.send("go")

        let handedOver = await agentWaitUntil { handed.count == 1 }
        XCTAssertTrue(handedOver, "\(handed)")
        XCTAssertNil(handed.first?.hostServer)
    }

    /// A message sent while the conversation isn't live goes back into the draft instead of vanishing.
    func testSendWhileNotLiveKeepsTheTextInTheDraft() async {
        let (session, transport) = makeSession(script: .liveOnStart)
        session.composerDraft = "and the logs"

        await session.send("check the build")

        XCTAssertEqual(session.composerDraft, "check the build and the logs")
        XCTAssertTrue(transport.sentTexts.isEmpty)
        XCTAssertTrue(session.transcript.isEmpty, "an unsent message shows as sent")
    }

    /// A message the transport fails to send goes back into the draft, and its bubble goes.
    func testFailedSendKeepsTheTextInTheDraft() async {
        let (session, transport) = makeSession(script: .liveOnStart)
        await session.launch(mode: .text)
        let wentLive = await agentWaitUntil { session.phase == .live }
        XCTAssertTrue(wentLive, "\(session.phase)")
        transport.failSend = true

        await session.send("check the build")

        XCTAssertEqual(session.composerDraft, "check the build")
        XCTAssertFalse(session.transcript.contains { if case .user = $0 { true } else { false } }, "an unsent message shows as sent")
        if case .failed = session.phase {} else { XCTFail("the failure isn't shown: \(session.phase)") }
    }

    func testAnswerMCPApprovalForwardsToTransport() async {
        let (session, transport) = makeSession(script: Self.mcpAndClientT9)
        session.toolHandler = { _ in .pending }
        await launchLive(session)
        await session.send("go")
        let arrived = await agentWaitUntil { session.toolRecord("mcp:t9") != nil && session.toolRecord("t9") != nil }
        XCTAssertTrue(arrived, "the scripted call never arrived")

        await session.answerMCPApproval(callID: "t9", approved: true)

        XCTAssertEqual(transport.mcpApprovals, ["t9": true])
        XCTAssertEqual(session.toolRecord("mcp:t9")?.status, .running)
        XCTAssertEqual(session.toolRecord("t9")?.status, .awaitingApproval, "the client call is still waiting")
        await session.answerMCPApproval(callID: "t9", approved: false)
        XCTAssertEqual(transport.log.filter { $0.hasPrefix("mcpApproval") }, ["mcpApproval(t9,true)"], "answered once")
    }

    func testResolvePendingToolIgnoresMCPRecords() async {
        let (session, transport) = makeSession(script: Self.mcpAndClientT9)
        session.toolHandler = { _ in .pending }
        await launchLive(session)
        await session.send("go")
        let arrived = await agentWaitUntil { session.toolRecord("mcp:t9") != nil }
        XCTAssertTrue(arrived, "the scripted call never arrived")

        await session.resolvePendingTool(callID: "mcp:t9", reply: .result("ran"))

        XCTAssertEqual(session.toolRecord("mcp:t9")?.status, .awaitingApproval)
        XCTAssertTrue(transport.sentToolResults.isEmpty)
        XCTAssertTrue(transport.mcpApprovals.isEmpty)
    }

    func testEndFailsMCPApprovalsWithoutAnswering() async {
        let (session, transport) = makeSession(script: Self.mcpAndClientT9)
        session.toolHandler = { _ in .pending }
        await launchLive(session)
        await session.send("go")
        let arrived = await agentWaitUntil { session.toolRecord("mcp:t9") != nil }
        XCTAssertTrue(arrived, "the scripted call never arrived")

        await session.end()
        await session.answerMCPApproval(callID: "t9", approved: true)

        XCTAssertEqual(session.toolRecord("mcp:t9")?.status, .failed("The conversation has ended."))
        XCTAssertTrue(transport.mcpApprovals.isEmpty)
    }

    func testResolveAfterConversationEndedMarksFailed() async {
        let (session, transport) = makeSession(script: .toolOnText(name: "close_window"))
        // The conversation ends while the approval is being asked for; the call is left pending.
        session.toolHandler = { [weak session] _ in
            await session?.end()
            return .pending
        }
        await launchLive(session)
        await session.send("go")
        _ = await agentWaitUntil { session.toolRecord("t1")?.status == .awaitingApproval }
        XCTAssertEqual(session.toolRecord("t1")?.status, .awaitingApproval)

        await session.resolvePendingTool(callID: "t1", reply: .result("closed"))

        XCTAssertEqual(session.toolRecord("t1")?.status, .failed("The conversation has ended."))
        XCTAssertEqual(transport.sentToolResults, [])
    }

    func testConversationChangesOnLaunchAndEnd() async {
        let (session, _) = makeSession(script: .liveOnStart)
        let initial = session.conversation
        await session.launch(mode: .text)
        let first = session.conversation
        XCTAssertNotEqual(first, initial)
        await session.launch(mode: .text)
        XCTAssertEqual(session.conversation, first, "rejoining a live conversation keeps it")
        await session.end()
        XCTAssertNotEqual(session.conversation, first)
    }

    func testSendAppendsUserAndAgentItems() async {
        let (session, _) = makeSession(script: .echo)
        await launchLive(session)
        await session.send("hello")
        let echoed = await agentWaitUntil { session.transcript.count == 2 }
        XCTAssertTrue(echoed, "\(session.transcript.map(\.plainText))")
        XCTAssertEqual(session.transcript.map(\.plainText), ["hello", "echo: hello"])
    }

    func testToolCallReachesHandlerAndRecordsResult() async {
        let (session, transport) = makeSession(script: .toolOnText(name: "list_servers"))
        session.toolHandler = { _ in .result(#"{"servers":[]}"#) }
        await launchLive(session)
        await session.send("what servers")
        _ = await agentWaitUntil { session.toolRecord("t1")?.status == .done }
        XCTAssertEqual(transport.toolReplies["t1"], .result(#"{"servers":[]}"#))
        XCTAssertEqual(session.toolRecord("t1")?.status, .done)
        XCTAssertEqual(session.toolRecord("t1")?.summary, #"server: "mac-mini", session: "logs""#)
    }

    func testImmediateReplyIsReturnedNotSent() async {
        let (session, transport) = makeSession(script: .toolOnText(name: "list_servers"))
        session.toolHandler = { _ in .result("ok") }
        await launchLive(session)
        await session.send("go")
        let replied = await agentWaitUntil { transport.toolReplies["t1"] != nil }
        XCTAssertTrue(replied, "the scripted call was never answered")
        XCTAssertEqual(transport.sentToolResults, [])
        XCTAssertEqual(transport.toolReplies["t1"], .result("ok"))
    }

    func testPendingThenResolveSendsOnce() async {
        let (session, transport) = makeSession(script: .toolOnText(name: "close_window"))
        session.toolHandler = { _ in .pending }
        await launchLive(session)
        await session.send("go")
        let arrived = await agentWaitUntil { session.toolRecord("t1") != nil }
        XCTAssertTrue(arrived, "the scripted call never arrived")
        await session.resolvePendingTool(callID: "t1", reply: .result("closed"))
        XCTAssertEqual(session.toolRecord("t1")?.status, .done)
        XCTAssertEqual(transport.sentToolResults, ["t1"])
    }

    func testDoubleResolveSendsOnce() async {
        let (session, transport) = makeSession(script: .toolOnText(name: "close_window"))
        session.toolHandler = { _ in .pending }
        await launchLive(session)
        await session.send("go")
        let arrived = await agentWaitUntil { session.toolRecord("t1") != nil }
        XCTAssertTrue(arrived, "the scripted call never arrived")
        async let a: Void = session.resolvePendingTool(callID: "t1", reply: .result("x"))
        async let b: Void = session.resolvePendingTool(callID: "t1", reply: .result("x"))
        _ = await (a, b)
        XCTAssertEqual(transport.sentToolResults, ["t1"])
    }

    func testResolveSendFailureMarksFailed() async {
        let (session, transport) = makeSession(script: .toolOnText(name: "close_window"))
        session.toolHandler = { _ in .pending }
        await launchLive(session)
        await session.send("go")
        let arrived = await agentWaitUntil { session.toolRecord("t1") != nil }
        XCTAssertTrue(arrived, "the scripted call never arrived")
        transport.failSendToolResult = true
        await session.resolvePendingTool(callID: "t1", reply: .result("x"))
        XCTAssertEqual(session.toolRecord("t1")?.status, .failed("Couldn't send the result to the agent."))
    }

    func testToggleMicFailureKeepsState() async {
        let (session, transport) = makeSession(script: .liveOnStart)
        await session.launch(mode: .voice)
        transport.failSetMicMuted = true
        await session.toggleMic()
        XCTAssertFalse(session.isMicMuted)
        transport.failSetMicMuted = false
        await session.toggleMic()
        XCTAssertTrue(session.isMicMuted)
    }

    func testRelaunchWhileLiveRedocksHiddenPresentation() async {
        let (session, transport) = makeSession(script: .liveOnStart)
        await session.launch(mode: .text)
        session.presentation = .hidden
        await session.launch(mode: .text)
        XCTAssertEqual(session.presentation, .docked)
        XCTAssertEqual(transport.startCount, 1)
    }

    func testStaleTransportToolCallIgnored() async {
        let old = ScriptedAgentTransport(script: .liveOnStart)
        let new = ScriptedAgentTransport(script: .liveOnStart)
        var transports = [old, new]
        let session = AgentSession(transportFactory: { transports.removeFirst() }, contextProvider: { [:] })
        var handled = 0
        session.toolHandler = { _ in handled += 1; return .result("x") }
        await session.launch(mode: .text)
        let staleHandler = old.toolHandler
        await session.end()
        await session.launch(mode: .text)
        let reply = await staleHandler?(AgentToolCall(id: "s", name: "n", arguments: Data("{}".utf8), expectsResponse: true))
        XCTAssertEqual(handled, 0)
        XCTAssertNil(session.toolRecord("s"))
        XCTAssertEqual(reply, .failure(message: "The conversation has ended.", userRejected: false))
    }

    func testFailedToolReplyMarksRecordFailed() async {
        let (session, transport) = makeSession(script: .toolOnText(name: "list_servers"))
        session.toolHandler = { _ in .failure(message: "No such server", userRejected: false) }
        await launchLive(session)
        await session.send("go")
        _ = await agentWaitUntil { session.toolRecord("t1")?.status == .failed("No such server") }
        XCTAssertEqual(session.toolRecord("t1")?.status, .failed("No such server"))
        XCTAssertEqual(transport.toolReplies["t1"], .failure(message: "No such server", userRejected: false))
    }

    func testPendingToolStaysAwaitingUntilResolved() async {
        let (session, transport) = makeSession(script: .toolOnText(name: "close_window"))
        session.toolHandler = { _ in .pending }
        await launchLive(session)
        await session.send("close it")
        _ = await agentWaitUntil { session.toolRecord("t1")?.status == .awaitingApproval }
        XCTAssertEqual(session.toolRecord("t1")?.status, .awaitingApproval)
        XCTAssertNil(transport.toolReplies["t1"])
        await session.resolvePendingTool(callID: "t1", reply: .failure(message: "Denied", userRejected: true))
        XCTAssertEqual(session.toolRecord("t1")?.status, .denied)
        XCTAssertEqual(transport.toolReplies["t1"], .failure(message: "Denied", userRejected: true))
    }

    func testTransportFailureThenRelaunchStartsNewConversation() async {
        let (session, transport) = makeSession(script: .failOnText)
        await launchLive(session)
        await session.send("boom")
        let failed = await agentWaitUntil { session.phase == .failed(message: "Connection lost") }
        XCTAssertTrue(failed, "\(session.phase)")
        await session.launch(mode: .text)
        XCTAssertEqual(transport.startCount, 2)
        let wentLive = await agentWaitUntil { session.phase == .live }
        XCTAssertTrue(wentLive, "\(session.phase)")
    }

    func testLaunchWithoutConfigurationRequestsSetup() async {
        let session = AgentSession(
            transportFactory: { throw AgentConfigurationError.missingAgent },
            contextProvider: { [:] })
        await session.launch(mode: .text)
        XCTAssertEqual(session.phase, .failed(message: "Set up the agent in Settings first."))
    }

    /// With no agent set up, a message from the drawer can't start a conversation: the phase says to set the agent
    /// up, the drawer stays, and the message goes back into the draft.
    func testSendingWithoutAnAgentKeepsTheDraftAndSaysToSetUp() async {
        let session = AgentSession(
            transportFactory: { throw AgentConfigurationError.missingAgent },
            contextProvider: { [:] })
        session.presentation = .expanded
        await session.sendStartingConversation("hello")
        XCTAssertEqual(session.phase, .failed(message: "Set up the agent in Settings first."))
        XCTAssertEqual(session.composerDraft, "hello")
        XCTAssertEqual(session.presentation, .expanded)
    }

    /// A message sent while the conversation connects goes once it is live; one sent with none starts it in text.
    func testAMessageSentBeforeLiveGoesOnceLive() async {
        let transport = ScriptedAgentTransport(script: AgentScript(steps: [
            AgentScript.Step(on: .start, emit: [.phase(.connecting), .delay(milliseconds: 100), .phase(.live)]),
        ]))
        let session = AgentSession(transportFactory: { transport }, contextProvider: { [:] })
        session.presentation = .expanded

        await session.sendStartingConversation("first")
        await session.sendStartingConversation("second")
        XCTAssertEqual(session.mode, .text)
        XCTAssertEqual(transport.startCount, 1, "a second message started another conversation")
        // The second joins the first while it waits, or goes after it once it has gone: in order either way.
        let sent = await agentWaitUntil {
            transport.sentTexts == ["first\nsecond"] || transport.sentTexts == ["first", "second"]
        }
        XCTAssertTrue(sent, "\(transport.sentTexts), phase \(session.phase)")
        XCTAssertEqual(session.composerDraft, "")
        XCTAssertEqual(session.presentation, .expanded)
    }

    /// UI tests can hold the end line longer, so a busy runner sees it; 4 s otherwise.
    func testTheEndLineLastsFourSecondsUnlessAUITestAsksForLonger() {
        XCTAssertEqual(AgentSession.endedLineDuration(environment: [:]), .seconds(4))
        XCTAssertEqual(
            AgentSession.endedLineDuration(environment: ["VOICEMUX_UI_TEST_AGENT_ENDED_LINE_MS": "12000"]), .seconds(12)
        )
        XCTAssertEqual(AgentSession.endedLineDuration(environment: ["VOICEMUX_UI_TEST_AGENT_ENDED_LINE_MS": "x"]), .seconds(4))
    }

    func testEndStopsTransport() async {
        let (session, transport) = makeSession(script: .liveOnStart)
        await session.launch(mode: .text)
        await session.end()
        XCTAssertEqual(session.phase, .ended(reason: nil))
        XCTAssertEqual(transport.endCount, 1)
    }

    func testFailedPhaseShowsMessageThenHides() async {
        let transport = ScriptedAgentTransport(script: .failOnText)
        let gate = AgentTestGate()
        var requested: [Duration] = []
        let session = AgentSession(
            transportFactory: { transport },
            contextProvider: { [:] },
            sleep: { duration in
                requested.append(duration)
                await gate.wait()
            })
        await launchLive(session)
        await session.send("boom")
        let failed = await agentWaitUntil { session.phase == .failed(message: "Connection lost") }
        XCTAssertTrue(failed, "\(session.phase)")

        // The dock keeps the error on screen until the clock runs out.
        let reached = await gate.reached()
        XCTAssertTrue(reached)
        XCTAssertEqual(requested, [.seconds(4)])
        XCTAssertEqual(session.presentation, .docked)

        gate.open()
        let hidden = await agentWaitUntil { session.presentation == .hidden }
        XCTAssertTrue(hidden)
    }

    func testRelaunchBeforeTheEndTimerKeepsTheDock() async {
        let gate = AgentTestGate()
        let transport = ScriptedAgentTransport(script: .liveOnStart)
        let session = AgentSession(
            transportFactory: { transport },
            contextProvider: { [:] },
            sleep: { _ in await gate.wait() })
        await session.launch(mode: .text)
        await session.end()
        let reached = await gate.reached()
        XCTAssertTrue(reached)

        await session.launch(mode: .text)
        gate.open()
        for _ in 0..<20 { await Task.yield() }
        let wentLive = await agentWaitUntil { session.phase == .live }
        XCTAssertTrue(wentLive, "\(session.phase)")
        XCTAssertEqual(session.presentation, .docked)
    }

    func testAudioLevelTicksDoNotRedrawSessionObservers() async {
        let script = AgentScript(steps: [
            .init(on: .start, emit: [.phase(.live)]),
            .init(on: .text, emit: [.audioLevel(0.4), .audioLevel(0.7)]),
        ])
        let (session, transport) = makeSession(script: script)
        await launchLive(session)
        var sessionChanges = 0
        var meterChanges = 0
        let sessionObservation = session.objectWillChange.sink { sessionChanges += 1 }
        let meterObservation = session.meter.objectWillChange.sink { meterChanges += 1 }

        // Straight to the transport, so the session's own send doesn't add a transcript item.
        try? await transport.send(text: "levels")

        // The ticks come through the transport's events task a moment later.
        let ticked = await agentWaitUntil { meterChanges == 2 }
        XCTAssertTrue(ticked, "meter changes: \(meterChanges)")
        XCTAssertEqual(session.audioLevel, 0.7)
        XCTAssertEqual(sessionChanges, 0)
        sessionObservation.cancel()
        meterObservation.cancel()
    }

    func testPushContextReachesTransport() async {
        let (session, transport) = makeSession(script: .liveOnStart)
        await launchLive(session)
        await session.pushContext("on pane %3")
        XCTAssertEqual(transport.contextUpdates, [AgentStyleInstruction.text, "on pane %3"])
    }

    // MARK: - Composer draft

    func testComposerDraftOutlastsTheEndAndGoesWithANewConversation() async {
        let (session, _) = makeSession(script: .liveOnStart)
        await session.launch(mode: .text)
        session.composerDraft = "half a thought"
        session.presentation = .expanded
        session.presentation = .docked
        XCTAssertEqual(session.composerDraft, "half a thought", "docking dropped the draft")

        // Launching the conversation already live keeps it going, and keeps the draft.
        await session.launch(mode: .text)
        XCTAssertEqual(session.composerDraft, "half a thought")

        await session.end()
        XCTAssertEqual(session.composerDraft, "half a thought", "the end dropped the draft")

        await session.launch(mode: .text)
        XCTAssertEqual(session.composerDraft, "", "a new conversation kept the old draft")
    }

    // MARK: - Composer focus request

    /// The Ask bar asks for the keyboard, then the launch fails: the request goes with it, so the next drawer
    /// that goes live doesn't take the keyboard unasked.
    func testComposerFocusRequestGoesWhenTheLaunchFails() async {
        let session = AgentSession(
            transportFactory: { throw AgentConfigurationError.missingAgent },
            contextProvider: { [:] }
        )
        session.composerFocusRequested = true
        await session.launch(mode: .text, presentation: .expanded)
        XCTAssertEqual(session.phase, .failed(message: AgentConfigurationError.missingAgent.localizedDescription))
        XCTAssertFalse(session.composerFocusRequested, "a failed launch kept the focus request")
    }

    /// The drawer is pulled down while the conversation still connects: the request goes with it.
    func testComposerFocusRequestGoesWhenTheDrawerGoesDownBeforeItIsLive() async {
        let (session, transport) = makeSession(script: .liveOnStart)
        let gate = AgentTestGate()
        transport.beforeStart = { await gate.wait() }
        session.composerFocusRequested = true
        let launch = Task { await session.launch(mode: .text, presentation: .expanded) }
        let reached = await gate.reached()
        XCTAssertTrue(reached)
        XCTAssertEqual(session.phase, .connecting)
        XCTAssertTrue(session.composerFocusRequested)

        session.presentation = .docked
        XCTAssertFalse(session.composerFocusRequested, "the dismissed drawer kept the focus request")

        gate.open()
        await launch.value
        let wentLive = await agentWaitUntil { session.phase == .live }
        XCTAssertTrue(wentLive, "\(session.phase)")
        session.presentation = .expanded
        XCTAssertFalse(session.composerFocusRequested, "a later drawer would take the keyboard unasked")
    }

    /// Expanding again keeps a request made for that drawer.
    func testComposerFocusRequestStaysWhileTheDrawerIsUp() async {
        let (session, transport) = makeSession(script: .liveOnStart)
        let gate = AgentTestGate()
        transport.beforeStart = { await gate.wait() }
        session.composerFocusRequested = true
        let launch = Task { await session.launch(mode: .text, presentation: .expanded) }
        _ = await gate.reached()
        gate.open()
        await launch.value
        XCTAssertEqual(session.presentation, .expanded)
        XCTAssertTrue(session.composerFocusRequested, "the request went before the composer could take it")
    }

    // MARK: - Text carried on by voice

    /// Two transports in turn, as the app makes a new one for each conversation.
    private func makeSessionWithTransports(_ count: Int) -> (AgentSession, [ScriptedAgentTransport]) {
        let transports = (0..<count).map { _ in ScriptedAgentTransport(script: .echo) }
        var next = 0
        let session = AgentSession(
            transportFactory: {
                defer { next += 1 }
                return transports[next]
            },
            contextProvider: { [:] }
        )
        return (session, transports)
    }

    func testVoiceFromALiveTextConversationKeepsItsTranscriptAndDraft() async {
        let (session, transports) = makeSessionWithTransports(2)
        await launchLive(session)
        for n in 1...6 {
            await session.send("message \(n)")
            let echoed = await agentWaitUntil { session.transcript.last?.plainText == "echo: message \(n)" }
            XCTAssertTrue(echoed, "\(session.transcript.map(\.plainText))")
        }
        session.composerDraft = "half a thought"
        let before = session.transcript.map(\.plainText)
        XCTAssertEqual(before.count, 12)

        await session.launch(mode: .voice, presentation: .voice)

        XCTAssertEqual(transports[1].log.first, "start(voice)")
        XCTAssertEqual(session.mode, .voice)
        XCTAssertEqual(session.composerDraft, "half a thought", "the switch to voice dropped the draft")
        XCTAssertEqual(session.transcript.map(\.plainText), before + ["Switched to voice"])
        guard case .divider = session.transcript.last else {
            return XCTFail("no divider at the switch: \(session.transcript)")
        }

        // The voice conversation's own items come after the divider and replace nothing that was kept.
        let voiceLive = await agentWaitUntil { session.phase == .live }
        XCTAssertTrue(voiceLive, "\(session.phase)")
        await session.send("after the switch")
        let echoed = await agentWaitUntil { session.transcript.last?.plainText == "echo: after the switch" }
        XCTAssertTrue(echoed, "\(session.transcript.map(\.plainText))")
        XCTAssertEqual(
            session.transcript.map(\.plainText),
            before + ["Switched to voice", "after the switch", "echo: after the switch"]
        )
    }

    func testVoiceFromALiveTextConversationIsToldItsLastTenMessagesOnceLive() async {
        let (session, transports) = makeSessionWithTransports(2)
        await launchLive(session)
        for n in 1...6 {
            await session.send("message \(n)")
            let echoed = await agentWaitUntil { session.transcript.last?.plainText == "echo: message \(n)" }
            XCTAssertTrue(echoed, "\(session.transcript.map(\.plainText))")
        }

        await session.launch(mode: .voice, presentation: .voice)

        let told = await agentWaitUntil { transports[1].contextUpdates.count == 2 }
        XCTAssertTrue(told, "the voice conversation wasn't told of the text one: \(transports[1].log)")
        XCTAssertEqual(transports[1].log.first, "start(voice)", "told before it was live: \(transports[1].log)")
        XCTAssertEqual(transports[1].contextUpdates.first, AgentStyleInstruction.text)
        let lines = transports[1].contextUpdates.last?.split(separator: "\n").map(String.init) ?? []
        XCTAssertEqual(lines.count, 11, "\(lines)")
        XCTAssertEqual(Array(lines.dropFirst()), [
            "User: message 2", "Agent: echo: message 2",
            "User: message 3", "Agent: echo: message 3",
            "User: message 4", "Agent: echo: message 4",
            "User: message 5", "Agent: echo: message 5",
            "User: message 6", "Agent: echo: message 6",
        ])
        XCTAssertEqual(transports[0].contextUpdates, [AgentStyleInstruction.text])
    }

    func testVoiceFromALiveTextConversationFailsItsWaitingApprovals() async {
        let (session, transport) = makeSession(script: .toolOnText(name: "close_window"))
        session.toolHandler = { _ in .pending }
        await launchLive(session)
        await session.send("go")
        _ = await agentWaitUntil { session.toolRecord("t1")?.status == .awaitingApproval }
        XCTAssertEqual(session.toolRecord("t1")?.status, .awaitingApproval)

        await session.launch(mode: .voice)

        let kept = session.transcript.compactMap { item -> AgentToolRecord? in
            if case .tool(let record) = item { record } else { nil }
        }
        XCTAssertEqual(kept.map(\.status), [.failed("The conversation has ended.")])
        XCTAssertEqual(transport.sentToolResults, [])
    }

    /// A call running when voice carries the text conversation on answers after the switch: its kept record
    /// says how it ended rather than running for good.
    func testACallRunningWhenVoiceCarriesOnShowsItsOutcome() async {
        let transports = [
            ScriptedAgentTransport(script: .toolOnText(name: "close_window")), ScriptedAgentTransport(script: .echo),
        ]
        var next = 0
        let session = AgentSession(
            transportFactory: {
                defer { next += 1 }
                return transports[next]
            },
            contextProvider: { [:] }
        )
        let gate = AgentTestGate()
        session.toolHandler = { _ in
            await gate.wait()
            return .result("closed")
        }
        await launchLive(session)
        let sending = Task { await session.send("go") }
        let reached = await gate.reached()
        XCTAssertTrue(reached, "the call never reached the handler")
        XCTAssertEqual(session.toolRecord("t1")?.status, .running)

        await session.launch(mode: .voice)
        gate.open()
        await sending.value

        let kept = session.transcript.compactMap { item -> AgentToolRecord? in
            if case .tool(let record) = item { record } else { nil }
        }
        let answered = await agentWaitUntil { kept.count == 1 && session.toolRecord(kept[0].id)?.status == .done }
        XCTAssertTrue(answered, "the carried call kept running: \(session.transcript)")
    }

    /// A call from a conversation whose transcript was cleared for a new one changes nothing in the new one,
    /// even a record that happens to have its id.
    func testACallFromAClearedConversationLeavesTheNewOneAlone() async {
        let transports = [
            ScriptedAgentTransport(script: .toolOnText(name: "close_window")),
            ScriptedAgentTransport(script: .toolOnText(name: "close_window")),
        ]
        var next = 0
        let session = AgentSession(
            transportFactory: {
                defer { next += 1 }
                return transports[next]
            },
            contextProvider: { [:] }
        )
        let first = AgentTestGate()
        var calls = 0
        session.toolHandler = { _ in
            calls += 1
            if calls == 1 {
                await first.wait()
                return .result("closed")
            }
            return .pending
        }
        await launchLive(session)
        let sending = Task { await session.send("go") }
        let reached = await first.reached()
        XCTAssertTrue(reached)
        await session.end()
        await launchLive(session)
        await session.send("again")
        _ = await agentWaitUntil { session.toolRecord("t1")?.status == .awaitingApproval }
        XCTAssertEqual(session.toolRecord("t1")?.status, .awaitingApproval)

        first.open()
        await sending.value
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(session.toolRecord("t1")?.status, .awaitingApproval, "the old call's answer landed on the new record")
    }

    func testVoiceAfterAnEndedTextConversationStartsClean() async {
        let (session, transports) = makeSessionWithTransports(2)
        await launchLive(session)
        await session.send("hello")
        session.composerDraft = "half a thought"
        await session.end()
        await session.launch(mode: .voice)

        XCTAssertTrue(session.transcript.isEmpty, "\(session.transcript)")
        XCTAssertEqual(session.composerDraft, "")
        await session.pushContext("probe") // waits for the style and anything carried on
        XCTAssertEqual(transports[1].contextUpdates, [AgentStyleInstruction.text, "probe"], "told of the ended one")
    }

    // MARK: - Presentation

    func testNewConversationStartsDockedWhateverThePresentation() async {
        for presentation in [AgentPresentation.hidden, .docked, .expanded, .voice] {
            let (session, transport) = makeSession(script: .liveOnStart)
            await session.launch(mode: .text)
            await session.end()
            session.presentation = presentation
            await session.launch(mode: .text)
            XCTAssertEqual(session.presentation, .docked, "after \(presentation)")
            XCTAssertEqual(transport.startCount, 2)
        }
    }

    func testSwitchingModeStartsDocked() async {
        let (session, _) = makeSession(script: .liveOnStart)
        await session.launch(mode: .voice)
        session.presentation = .voice
        await session.launch(mode: .text)
        XCTAssertEqual(session.mode, .text)
        XCTAssertEqual(session.presentation, .docked)
    }

    func testRelaunchWhileLiveKeepsAShownPresentation() async {
        for presentation in [AgentPresentation.docked, .expanded, .voice] {
            let (session, transport) = makeSession(script: .liveOnStart)
            await session.launch(mode: .text)
            session.presentation = presentation
            await session.launch(mode: .text)
            XCTAssertEqual(session.presentation, presentation)
            XCTAssertEqual(transport.startCount, 1)
        }
    }

    func testEndTimerLeavesExpandedAndVoiceAlone() async {
        for presentation in [AgentPresentation.expanded, .voice] {
            let clock = AgentManualSleep()
            let session = AgentSession(
                transportFactory: { ScriptedAgentTransport(script: .liveOnStart) },
                contextProvider: { [:] },
                sleep: clock.sleep)
            await session.launch(mode: .text)
            session.presentation = presentation
            await session.end()
            let armed = await clock.reached(1)
            XCTAssertTrue(armed)

            clock.fireAll()
            for _ in 0..<20 { await Task.yield() }
            XCTAssertEqual(session.presentation, presentation)
            XCTAssertEqual(clock.requests, 1, "the timer is not re-armed while away from the dock")
        }
    }

    func testReturningToTheDockAfterTheEndRestartsTheTimer() async {
        let clock = AgentManualSleep()
        let session = AgentSession(
            transportFactory: { ScriptedAgentTransport(script: .liveOnStart) },
            contextProvider: { [:] },
            sleep: clock.sleep)
        await session.launch(mode: .text)
        session.presentation = .expanded
        await session.end()
        let armed = await clock.reached(1)
        XCTAssertTrue(armed)
        clock.fireAll()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(session.presentation, .expanded)

        // Closing the drawer onto the dock shows the end line for its full time, then hides.
        session.presentation = .docked
        let rearmed = await clock.reached(2)
        XCTAssertTrue(rearmed)
        XCTAssertEqual(session.presentation, .docked)
        clock.fireAll()
        let hidden = await agentWaitUntil { session.presentation == .hidden }
        XCTAssertTrue(hidden)
    }

    func testReturningToTheDockWhileLiveDoesNotArmTheTimer() async {
        let clock = AgentManualSleep()
        let session = AgentSession(
            transportFactory: { ScriptedAgentTransport(script: .liveOnStart) },
            contextProvider: { [:] },
            sleep: clock.sleep)
        await session.launch(mode: .text)
        session.presentation = .expanded
        session.presentation = .docked
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(clock.requests, 0)
    }
}

/// A sleep that returns only when the test fires it, counting each request.
@MainActor final class AgentManualSleep {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var requests = 0

    var sleep: @MainActor (Duration) async -> Void {
        { [self] _ in
            requests += 1
            await withCheckedContinuation { waiters.append($0) }
        }
    }

    func fireAll() {
        let pending = waiters
        waiters = []
        pending.forEach { $0.resume() }
    }

    /// Whether `count` sleeps have been requested within a second.
    func reached(_ count: Int) async -> Bool {
        await agentWaitUntil { requests >= count }
    }
}

final class AgentToolSummaryTests: XCTestCase {
    func testFormatsSortedKeysWithQuotedStrings() {
        let data = Data(#"{"session":"logs","server":"mac-mini"}"#.utf8)
        XCTAssertEqual(AgentToolSummary.format(name: "x", arguments: data), #"server: "mac-mini", session: "logs""#)
    }

    func testFormatsArraysAndNumbers() {
        let data = Data(#"{"panes":["%1","%2"],"lines":40,"all":true}"#.utf8)
        XCTAssertEqual(AgentToolSummary.format(name: "x", arguments: data), "all: true, lines: 40, panes: [%1, %2]")
    }

    func testInvalidJSONFallsBackToRawText() {
        XCTAssertEqual(AgentToolSummary.format(name: "x", arguments: Data("not json".utf8)), "not json")
    }
}
