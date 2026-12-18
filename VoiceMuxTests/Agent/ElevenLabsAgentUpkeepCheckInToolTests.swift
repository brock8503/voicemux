import XCTest
@testable import VoiceMux

/// What the upkeep says about the call that is starting: it has `schedule_check_in` only when the agent had it as
/// read; a sync that attaches it serves the next call; no key and any failure are said as such.
@MainActor
final class ElevenLabsAgentUpkeepCheckInToolTests: XCTestCase {
    private struct Failed: Error {}

    private func upkeep(
        key: String? = "sk_test", hasCheckIn: Bool, inSync: Bool, syncFails: Bool = false, loadFails: Bool = false,
        sticks: Bool = true, isEnabled: Bool = true
    ) -> ElevenLabsAgentUpkeep {
        ElevenLabsAgentUpkeep(
            dependencies: ElevenLabsAgentUpkeep.Dependencies(
                apiKey: { key },
                toolSync: { _, _ in
                    guard !inSync else { return .init(hasCheckIn: hasCheckIn) }
                    return .init(hasCheckIn: hasCheckIn, plan: "attach=schedule_check_in") {
                        if syncFails { throw Failed() }
                        guard sticks else { return .init(hasCheckIn: hasCheckIn, plan: "attach=schedule_check_in") }
                        return .init(hasCheckIn: true)
                    }
                },
                load: { _, _ in
                    if loadFails { throw Failed() }
                    return ElevenLabsAgentSettings(
                        name: "VoiceMux", prompt: "p", firstMessage: ElevenLabsCheckInOpening.placeholder,
                        updatedAt: nil, versionID: "v1", toolIDs: []
                    )
                },
                saveFirstMessage: { _, _, _, _ in true },
                keepGreeting: { _, _ in }
            ),
            isEnabled: isEnabled
        )
    }

    private func toolAfterCallStart(_ upkeep: ElevenLabsAgentUpkeep) async -> ElevenLabsAgentUpkeep.CheckInTool {
        upkeep.callStarting(agentID: "agent_123")
        return await upkeep.callCheckInTool()
    }

    func testAToolOnTheAgentIsOnThisCall() async {
        let inSync = await toolAfterCallStart(upkeep(hasCheckIn: true, inSync: true))
        XCTAssertEqual(inSync, .onCall)
        let otherToolsChanged = await toolAfterCallStart(upkeep(hasCheckIn: true, inSync: false))
        XCTAssertEqual(otherToolsChanged, .onCall)
    }

    func testAToolTheSyncAttachesIsForTheNextCall() async {
        let tool = await toolAfterCallStart(upkeep(hasCheckIn: false, inSync: false))
        XCTAssertEqual(tool, .nextCall)
    }

    /// The agent read again after the sync still lacks the tool: the write didn't stick, so the next call won't
    /// have it either.
    func testAToolThatDoesntStickIsUnknown() async {
        let tool = await toolAfterCallStart(upkeep(hasCheckIn: false, inSync: false, sticks: false))
        XCTAssertEqual(tool, .unknown)
    }

    func testNoKeyIsSaid() async {
        let tool = await toolAfterCallStart(upkeep(key: nil, hasCheckIn: false, inSync: false))
        XCTAssertEqual(tool, .noKey)
    }

    func testAFailedSyncOrAnOffUpkeepIsUnknown() async {
        let failed = await toolAfterCallStart(upkeep(hasCheckIn: false, inSync: false, syncFails: true))
        XCTAssertEqual(failed, .unknown)
        let off = await toolAfterCallStart(upkeep(hasCheckIn: true, inSync: true, isEnabled: false))
        XCTAssertEqual(off, .unknown)
    }

    func testAToolReadBeforeALaterFailureIsStillOnTheCall() async {
        let tool = await toolAfterCallStart(upkeep(hasCheckIn: true, inSync: true, loadFails: true))
        XCTAssertEqual(tool, .onCall, "the first message failing doesn't take the tool off this call")
    }

    /// Attached (matching or not) or as a legacy inline copy, the tool is on the agent; one the plan creates or
    /// adopts isn't yet.
    func testThePlanCountsAttachedAndInlineToolsAsOnTheAgent() async throws {
        let api = FakeElevenLabs(
            agent: Self.agent(["i1", "i2"], inline: [.object(Self.tool("c_inline"))]),
            workspace: [
                "i1": Self.tool("a_same"), "i2": Self.tool("b_changed", "old"), "i3": Self.tool("d_adopt", "old")
            ]
        )
        let names = ["a_same", "b_changed", "c_inline", "d_adopt", "e_create"]
        let sync = ElevenLabsToolSync(
            http: api, desired: names.map { Self.tool($0) }, catalogNames: Set(names)
        )
        let plan = try await sync.plan(agentID: "agent_01jxtest", apiKey: "sk_test")
        XCTAssertEqual(names.filter(plan.isOnAgent), ["a_same", "b_changed", "c_inline"])
    }

    private static func tool(_ name: String, _ description: String = "d") -> [String: JSONValue] {
        [
            "type": .string("client"), "name": .string(name), "description": .string(description),
            "parameters": .object(["type": .string("object"), "properties": .object([:])]),
            "expects_response": .bool(true), "response_timeout_secs": .number(20)
        ]
    }

    private static func agent(_ toolIDs: [String], inline: [JSONValue]) -> [String: JSONValue] {
        let prompt: JSONValue = .object(["tool_ids": .array(toolIDs.map(JSONValue.string)), "tools": .array(inline)])
        return ["name": .string("VoiceMux"), "conversation_config": .object(["agent": .object(["prompt": prompt])])]
    }
}
