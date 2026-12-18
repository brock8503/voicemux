import XCTest
@testable import VoiceMux

/// Tools the app removed, such as Herdr's open_herdr_workspace: the sync detaches every attached copy and drops
/// inline ones, and leaves client tools with names it never had alone.
final class ElevenLabsToolSyncRetiredTests: XCTestCase {
    private let key = "sk_test_secret_123"
    private let agentID = "agent_01jxtest"

    func testRetiredToolsAreDetachedAndDroppedAndOthersKept() async throws {
        let api = FakeElevenLabs(
            agent: Self.agent(
                ["i1", "herdr1", "herdr2", "agents", "mine"], inline: [.object(Self.tool("open_herdr_workspace"))]
            ),
            workspace: [
                "i1": Self.tool("list_servers"), "herdr1": Self.tool("open_herdr_workspace"),
                "herdr2": Self.tool("open_herdr_workspace"), "agents": Self.tool("list_agents"),
                "mine": Self.tool("my_own_tool")
            ]
        )
        let sync = ElevenLabsToolSync(http: api, desired: [Self.tool("list_servers")], catalogNames: ["list_servers"])

        let plan = try await sync.plan(agentID: agentID, apiKey: key)

        XCTAssertEqual(plan.detach, ["list_agents", "open_herdr_workspace"])
        XCTAssertEqual(plan.dropInline, ["open_herdr_workspace"])
        XCTAssertEqual(plan.unchanged, ["list_servers"])
        XCTAssertFalse(plan.isInSync)
        _ = try await sync.apply(plan, agentID: agentID, apiKey: key)
        XCTAssertEqual(api.agentPromptPatches, [
            ["tool_ids": .array([.string("i1"), .string("mine")])],
            ["tools": .array([])]
        ])
        XCTAssertNotNil(api.workspace["herdr1"], "detached, never deleted")
    }

    func testARetiredNameTheCatalogHasAgainIsTheCatalogs() async throws {
        let api = FakeElevenLabs(
            agent: Self.agent(["agents"], inline: []), workspace: ["agents": Self.tool("list_agents")]
        )
        let sync = ElevenLabsToolSync(http: api, desired: [Self.tool("list_agents")], catalogNames: ["list_agents"])

        let plan = try await sync.plan(agentID: agentID, apiKey: key)

        XCTAssertTrue(plan.isInSync)
        XCTAssertEqual(plan.unchanged, ["list_agents"])
    }

    func testTheAppsCatalogHasNoRetiredName() {
        let names = Set(VoiceMuxToolCatalog.all(fullControl: true).map(\.name))
        XCTAssertTrue(names.isDisjoint(with: ElevenLabsToolSync.retiredNames))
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
