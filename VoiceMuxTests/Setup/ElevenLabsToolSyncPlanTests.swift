import XCTest
@testable import VoiceMux

/// How `ElevenLabsToolSync.plan` sorts each catalog tool, in the cases `ElevenLabsToolSyncTests` leaves out.
final class ElevenLabsToolSyncPlanTests: XCTestCase {
    private let key = "sk_test_secret_123"
    private let agentID = "agent_01jxtest"

    /// An attached tool that matches is unchanged, unless a legacy inline copy is still on the agent: then the plan
    /// drops the copy and keeps the attached tool's id.
    func testAMatchingToolWithAnInlineCopyIsNotUnchanged() async throws {
        let api = FakeElevenLabs(
            agent: Self.agent(["i1", "i2"], inline: [.object(Self.tool("list_servers"))]),
            workspace: ["i1": Self.tool("list_servers"), "i2": Self.tool("list_sessions")]
        )
        let sync = ElevenLabsToolSync(
            http: api, desired: [Self.tool("list_servers"), Self.tool("list_sessions")],
            catalogNames: ["list_servers", "list_sessions"]
        )

        let plan = try await sync.plan(agentID: agentID, apiKey: key)

        XCTAssertEqual(plan.unchanged, ["list_sessions"])
        XCTAssertEqual(plan.dropInline, ["list_servers"])
        XCTAssertEqual(plan.update + plan.create + plan.adopt + plan.attach + plan.detach, [])
        XCTAssertFalse(plan.isInSync)
        _ = try await sync.apply(plan, agentID: agentID, apiKey: key)
        XCTAssertEqual(api.writes.map(\.method), ["PATCH"])
        XCTAssertEqual(api.agentPromptPatches, [["tools": .array([])]], "the ids are left as they are")
    }

    private static func tool(_ name: String) -> [String: JSONValue] {
        [
            "type": .string("client"), "name": .string(name), "description": .string("d"),
            "parameters": .object(["type": .string("object"), "properties": .object([:])]),
            "expects_response": .bool(true), "response_timeout_secs": .number(20)
        ]
    }

    private static func agent(_ toolIDs: [String], inline: [JSONValue]) -> [String: JSONValue] {
        let prompt: JSONValue = .object(["tool_ids": .array(toolIDs.map(JSONValue.string)), "tools": .array(inline)])
        return ["name": .string("VoiceMux"), "conversation_config": .object(["agent": .object(["prompt": prompt])])]
    }
}
