import Foundation
import XCTest
@testable import VoiceMux

/// The in-app tool sync, against a fake of the ElevenLabs agent and tool endpoints: the cases of
/// `scripts/test_sync_agent_tools.py` that apply to the app, plus what the wizard adds (a plan shown before Apply,
/// adoption by default, errors that name only the step and the status).
final class ElevenLabsToolSyncTests: XCTestCase {
    private typealias Sync = ElevenLabsToolSync
    private let key = "sk_test_secret_123"
    private let agentID = "agent_01jxtest"

    // MARK: Plan and apply

    func testAnAgentInSyncWritesNothing() async throws {
        let api = FakeElevenLabs(agent: agent(["i1", "i2", "i3"]), workspace: [
            "i1": tool("list_servers"), "i2": tool("list_sessions", "new text"), "i3": tool("get_screen_state"),
        ])
        let sync = makeSync(api)

        let plan = try await sync.plan(agentID: agentID, apiKey: key)
        XCTAssertTrue(plan.isInSync)
        XCTAssertEqual(plan.unchanged.sorted(), ["get_screen_state", "list_servers", "list_sessions"])
        _ = try await sync.apply(plan, agentID: agentID, apiKey: key)

        XCTAssertEqual(api.writes, [])
    }

    /// Updates a changed tool, creates a missing one, detaches one the catalog dropped, and drops the legacy inline
    /// copy only after its replacement is attached. Webhooks, attached or inline, are kept as they are.
    func testAPlanUpdatesCreatesDetachesAndKeepsWhatIsntVoiceMuxs() async throws {
        let api = scenario()
        let sync = makeSync(api)

        let plan = try await sync.plan(agentID: agentID, apiKey: key)
        XCTAssertEqual(plan.agentName, "VoiceMux")
        XCTAssertEqual(plan.update, ["list_sessions"])
        XCTAssertEqual(plan.create, ["get_screen_state"])
        XCTAssertEqual(plan.detach, ["get_settings"])
        XCTAssertEqual(plan.dropInline, ["get_screen_state"])
        XCTAssertEqual(plan.unchanged, ["list_servers"])
        XCTAssertEqual(plan.adopt, [])
        XCTAssertEqual(api.writes, [], "planning writes nothing")

        let report = try await sync.apply(plan, agentID: agentID, apiKey: key)

        XCTAssertEqual(report, Sync.Report(created: 1, updated: 1, attached: 1, detached: 1))
        XCTAssertEqual(api.writes.map(\.method), ["PATCH", "POST", "PATCH", "PATCH"])
        XCTAssertEqual(api.writes[0].path, "/v1/convai/tools/tool_b")
        let patches = api.agentPromptPatches
        XCTAssertEqual(patches.count, 2, "tool_ids and tools are never sent together")
        XCTAssertEqual(patches[0].keys.sorted(), ["tool_ids"])
        let ids = ["tool_a", "tool_b", "tool_hook", "tool_new1"].map(JSONValue.string)
        XCTAssertEqual(patches[0]["tool_ids"], .array(ids))
        let webhook = JSONValue.object(["type": .string("webhook"), "name": .string("keep_me")])
        XCTAssertEqual(patches[1], ["tools": .array([webhook])])
        XCTAssertEqual(api.workspace["tool_hook"], ["type": .string("webhook"), "name": .string("alpha_hook")])
        XCTAssertNotNil(api.workspace["tool_old"], "a detached tool is never deleted")
    }

    /// Detach removes from the agent only a client tool with a VoiceMux name the catalog no longer has, shown by
    /// name in the plan. The user's own tools stay attached, deleted or not: a client tool with another name, an
    /// MCP tool, a webhook, and inline copies of any of them.
    func testDetachTouchesOnlyVoiceMuxNamedToolsTheCatalogDropped() async throws {
        let mine = tool("my_lookup")
        let mcp: [String: JSONValue] = ["type": .string("mcp"), "name": .string("list_servers")]
        let api = FakeElevenLabs(
            agent: agent(["tool_mine", "tool_mcp", "tool_dropped", "tool_kept"], inline: [.object(tool("my_inline"))]),
            workspace: [
                "tool_mine": mine,
                "tool_mcp": mcp,
                "tool_dropped": tool("get_settings"),
                "tool_kept": tool("list_servers"),
            ]
        )
        let sync = makeSync(api, desired: [tool("list_servers")])

        let plan = try await sync.plan(agentID: agentID, apiKey: key)
        XCTAssertEqual(plan.detach, ["get_settings"])
        XCTAssertEqual(plan.dropInline, [])
        _ = try await sync.apply(plan, agentID: agentID, apiKey: key)

        let ids = ["tool_mine", "tool_mcp", "tool_kept"].map(JSONValue.string)
        XCTAssertEqual(api.agentPromptPatches, [["tool_ids": .array(ids)]], "only tool_ids changes")
        XCTAssertEqual(api.workspace["tool_mine"], mine)
        XCTAssertEqual(api.workspace["tool_mcp"], mcp)
        XCTAssertNotNil(api.workspace["tool_dropped"], "detached, never deleted")
        XCTAssertFalse(api.writes.contains { $0.method == "DELETE" })
    }

    /// The script skips these without --adopt-existing; the wizard shows them in its plan and adopts them.
    func testAnUnattachedToolWithAVoiceMuxNameIsAdopted() async throws {
        let api = FakeElevenLabs(agent: agent([]), workspace: ["shared1": tool("list_servers", "someone else's")])
        let sync = makeSync(api, desired: [tool("list_servers")])

        let plan = try await sync.plan(agentID: agentID, apiKey: key)
        XCTAssertEqual(plan.adopt, ["list_servers"])
        _ = try await sync.apply(plan, agentID: agentID, apiKey: key)

        XCTAssertEqual(api.workspace["shared1"]?["description"], .string("d"))
        XCTAssertEqual(api.agentPromptPatches.first?["tool_ids"], .array([.string("shared1")]))
    }

    func testAnIdenticalUnattachedToolIsAttachedAsItIs() async throws {
        let api = FakeElevenLabs(agent: agent(["i1"]), workspace: [
            "same1": tool("list_servers"), "i1": tool("list_sessions"),
        ])
        let sync = makeSync(api, desired: [tool("list_servers"), tool("list_sessions")])

        let plan = try await sync.plan(agentID: agentID, apiKey: key)
        XCTAssertEqual(plan.attach, ["list_servers"])
        _ = try await sync.apply(plan, agentID: agentID, apiKey: key)

        XCTAssertEqual(api.writes.map(\.method), ["PATCH"])
        XCTAssertEqual(api.agentPromptPatches, [["tool_ids": .array([.string("i1"), .string("same1")])]])
    }

    func testTwoWorkspaceToolsWithOneVoiceMuxNameStopTheSync() async throws {
        let api = FakeElevenLabs(agent: agent([]), workspace: [
            "shared1": tool("list_servers"), "shared2": tool("list_servers", "other"),
        ])

        await assertThrows(Sync.Failure.duplicateWorkspaceTool) {
            _ = try await self.makeSync(api).plan(agentID: self.agentID, apiKey: self.key)
        }
        XCTAssertEqual(api.writes, [])
    }

    /// The agent patch fails after three tools were made. Running the sync again attaches them: no duplicates.
    func testASyncThatFailsPartWayCreatesNoDuplicateWhenRunAgain() async throws {
        let api = FakeElevenLabs(agent: agent([]), workspace: [:])
        api.failAgentPatches = 500
        let sync = makeSync(api)

        let plan = try await sync.plan(agentID: agentID, apiKey: key)
        await assertThrows(Sync.Failure.partiallyApplied(.http(.attachTools, status: 500), created: 3)) {
            _ = try await sync.apply(plan, agentID: self.agentID, apiKey: self.key)
        }

        api.failAgentPatches = nil
        api.requests.removeAll()
        let again = try await sync.plan(agentID: agentID, apiKey: key)
        XCTAssertEqual(again.create, [])
        XCTAssertEqual(again.attach.sorted(), ["get_screen_state", "list_servers", "list_sessions"])
        _ = try await sync.apply(again, agentID: agentID, apiKey: key)
        XCTAssertFalse(api.writes.contains { $0.method == "POST" })
    }

    func testListingStopsOnARepeatedCursor() async throws {
        let api = FakeElevenLabs(agent: agent([]), workspace: ["a": tool("list_servers")])
        api.pages = ["c1", "c1"]

        _ = try await makeSync(api).plan(agentID: agentID, apiKey: key)

        let listings = api.requests.filter { $0.path.hasPrefix("/v1/convai/tools?") }
        XCTAssertEqual(listings.count, 2)
        XCTAssertTrue(listings[1].path.contains("cursor=c1"))
    }

    // MARK: The key and what errors say

    func testRequestsGoOnlyToTheAPIWithTheKeyInTheirHeader() async throws {
        let api = scenario()
        let sync = makeSync(api)
        _ = try await sync.apply(try await sync.plan(agentID: agentID, apiKey: key), agentID: agentID, apiKey: key)

        XCTAssertFalse(api.requests.isEmpty)
        for request in api.requests {
            XCTAssertEqual(request.host, "api.elevenlabs.io")
            XCTAssertEqual(request.keyHeader, key)
            XCTAssertFalse(request.url.contains(key))
        }
    }

    /// The page and the log show an error's description and code: the step and the status, never the body (which
    /// can echo the key), the agent ID or the key.
    func testAnErrorNamesTheStepAndStatusOnly() async throws {
        let api = FakeElevenLabs(agent: agent([]), workspace: [:])
        api.failAgentRead = (401, "{\"detail\": \"invalid key \(key) for \(agentID)\"}")

        do {
            _ = try await makeSync(api).plan(agentID: agentID, apiKey: key)
            XCTFail("the read should fail")
        } catch {
            XCTAssertEqual(error as? Sync.Failure, .http(.readAgent, status: 401))
            let ns = error as NSError
            XCTAssertEqual(ns.code, 401)
            let logged = VoiceMuxLogger.errorFields(error).map { $0.1 }.joined()
            let text = ns.localizedDescription + "\(ns.userInfo)" + logged
            XCTAssertTrue(text.contains("Reading the agent"))
            XCTAssertTrue(text.contains("401"))
            XCTAssertFalse(text.contains(key))
            XCTAssertFalse(text.contains(agentID))
            XCTAssertFalse(text.contains("invalid key"))
        }
    }

    func testANetworkFailureNamesItsStep() async throws {
        let api = FakeElevenLabs(agent: agent([]), workspace: [:])
        api.networkError = URLError(.notConnectedToInternet)

        await assertThrows(Sync.Failure.network(.readAgent, .notConnectedToInternet)) {
            _ = try await self.makeSync(api).plan(agentID: self.agentID, apiKey: self.key)
        }
    }

    func testAnAgentIDThatCantBeOneIsRefusedBeforeAnyRequest() async throws {
        let api = FakeElevenLabs(agent: agent([]), workspace: [:])

        for bad in ["", "agent/../x", "agent 1", "agent_1?x=y"] {
            await assertThrows(Sync.Failure.invalidAgentID) {
                _ = try await self.makeSync(api).plan(agentID: bad, apiKey: self.key)
            }
        }
        XCTAssertEqual(api.requests, [])
    }

    // MARK: The app's catalog and session

    func testFullControlAddsTheTmuxToolAndOnlyThen() throws {
        let plain = try Sync(http: FakeElevenLabs(agent: [:], workspace: [:]), fullControl: false)
        let full = try Sync(http: FakeElevenLabs(agent: [:], workspace: [:]), fullControl: true)
        let names = { (sync: Sync) in sync.desired.compactMap { tool -> String? in
            if case .string(let name) = tool["name"] { return name }
            return nil
        } }

        XCTAssertFalse(names(plain).contains("tmux"))
        XCTAssertTrue(names(full).contains("tmux"))
        XCTAssertEqual(Set(names(full)), Set(names(plain)).union(["tmux"]))
        XCTAssertTrue(plain.catalogNames.contains("tmux"), "a tmux tool synced before is still VoiceMux's to detach")
    }

    func testTheAppsSessionRefusesRedirectsAndKeepsNothing() {
        let http = URLSessionHTTP()
        let redirect = expectation(description: "redirect answered")
        http.urlSession(
            URLSession.shared,
            task: URLSession.shared.dataTask(with: URL(string: "https://api.elevenlabs.io")!),
            willPerformHTTPRedirection: HTTPURLResponse(),
            newRequest: URLRequest(url: URL(string: "https://example.com")!)
        ) { request in
            XCTAssertNil(request, "the key's header must not follow a redirect")
            redirect.fulfill()
        }
        wait(for: [redirect], timeout: 1)
    }

    // MARK: Helpers

    private func makeSync(_ api: FakeElevenLabs, desired: [[String: JSONValue]]? = nil) -> Sync {
        Sync(
            http: api,
            desired: desired ?? [tool("list_servers"), tool("list_sessions", "new text"), tool("get_screen_state")],
            catalogNames: ["list_servers", "list_sessions", "get_screen_state", "get_settings", "tmux"]
        )
    }

    /// The script tests' scenario: one tool unchanged, one changed, one the catalog dropped, a webhook attached, and
    /// inline a webhook and a legacy copy of a catalog tool.
    private func scenario() -> FakeElevenLabs {
        FakeElevenLabs(
            agent: agent(["tool_a", "tool_b", "tool_old", "tool_hook"], inline: [
                .object(["type": .string("webhook"), "name": .string("keep_me")]),
                .object(tool("get_screen_state", "legacy")),
            ]),
            workspace: [
                "tool_a": tool("list_servers"),
                "tool_b": tool("list_sessions", "old text"),
                "tool_old": tool("get_settings"),
                "tool_hook": ["type": .string("webhook"), "name": .string("alpha_hook")],
            ]
        )
    }

    private func assertThrows(
        _ expected: Sync.Failure,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ body: () async throws -> Void
    ) async {
        do {
            try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? Sync.Failure, expected, file: file, line: line)
        }
    }
}

private func tool(_ name: String, _ description: String = "d") -> [String: JSONValue] {
    [
        "type": .string("client"), "name": .string(name), "description": .string(description),
        "parameters": .object(["type": .string("object"), "properties": .object([:])]),
        "expects_response": .bool(true), "response_timeout_secs": .number(20),
    ]
}

private func agent(_ toolIDs: [String], inline: [JSONValue] = []) -> [String: JSONValue] {
    [
        "name": .string("VoiceMux"),
        "conversation_config": .object(["agent": .object(["prompt": .object([
            "tool_ids": .array(toolIDs.map(JSONValue.string)), "tools": .array(inline),
        ])])]),
    ]
}

/// The agent and workspace-tool endpoints, kept in memory. Records every request.
private final class FakeElevenLabs: ElevenLabsToolSync.HTTP, @unchecked Sendable {
    struct Recorded: Equatable {
        let method: String
        let path: String
        let url: String
        let host: String?
        let keyHeader: String?
        let body: JSONValue?
    }

    private let lock = NSLock()
    var agent: [String: JSONValue]
    var workspace: [String: [String: JSONValue]]
    var requests: [Recorded] = []
    /// Cursors handed out on successive listings; a listing with one says there is more.
    var pages: [String] = []
    var failAgentPatches: Int?
    var failAgentRead: (Int, String)?
    var networkError: URLError?
    private var nextID = 1

    init(agent: [String: JSONValue], workspace: [String: [String: JSONValue]]) {
        self.agent = agent
        self.workspace = workspace
    }

    var writes: [Recorded] { requests.filter { $0.method != "GET" } }

    var agentPromptPatches: [[String: JSONValue]] {
        writes.filter { $0.method == "PATCH" && $0.path.hasPrefix("/v1/convai/agents/") }.compactMap { request in
            guard case .object(let body) = request.body,
                  case .object(let config) = body["conversation_config"],
                  case .object(let agent) = config["agent"],
                  case .object(let prompt) = agent["prompt"] else { return nil }
            return prompt
        }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try lock.withLock { try handle(request) }
    }

    private func handle(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let path = url.path + (url.query.map { "?" + $0 } ?? "")
        let body = request.httpBody.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
        let method = request.httpMethod ?? "GET"
        requests.append(Recorded(
            method: method, path: path, url: url.absoluteString, host: url.host,
            keyHeader: request.value(forHTTPHeaderField: "xi-api-key"), body: body
        ))
        if let networkError { throw networkError }
        func answer(_ value: JSONValue, status: Int = 200) -> (Data, HTTPURLResponse) {
            (value.jsonData, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        func config(_ body: JSONValue?) -> [String: JSONValue] {
            guard case .object(let object) = body, case .object(let config) = object["tool_config"] else { return [:] }
            return config
        }
        switch (method, url.path) {
        case ("GET", let p) where p.hasPrefix("/v1/convai/agents/"):
            if let (status, text) = failAgentRead {
                let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
                return (Data(text.utf8), response)
            }
            return answer(.object(agent))
        case ("GET", "/v1/convai/tools"):
            let tools = workspace.sorted { $0.key < $1.key }.map { id, config in
                JSONValue.object(["id": .string(id), "tool_config": .object(config)])
            }
            var page: [String: JSONValue] = ["tools": .array(tools), "has_more": .bool(false)]
            if !pages.isEmpty {
                page["has_more"] = .bool(true)
                page["next_cursor"] = .string(pages.removeFirst())
            }
            return answer(.object(page))
        case ("POST", "/v1/convai/tools"):
            let id = "tool_new\(nextID)"
            nextID += 1
            workspace[id] = config(body)
            return answer(.object(["id": .string(id)]))
        case ("PATCH", let p) where p.hasPrefix("/v1/convai/tools/"):
            workspace[url.lastPathComponent] = config(body)
            return answer(.object([:]))
        case ("PATCH", let p) where p.hasPrefix("/v1/convai/agents/"):
            if let status = failAgentPatches { return answer(.object([:]), status: status) }
            return answer(.object([:]))
        default:
            XCTFail("unexpected \(method) \(path)")
            return answer(.object([:]), status: 500)
        }
    }
}
