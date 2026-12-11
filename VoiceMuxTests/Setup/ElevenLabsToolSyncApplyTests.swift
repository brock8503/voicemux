import XCTest
@testable import VoiceMux

/// What `ElevenLabsToolSync.apply` throws when a write goes wrong, in the cases `ElevenLabsToolSyncTests` leaves out.
final class ElevenLabsToolSyncApplyTests: XCTestCase {
    private typealias Failure = ElevenLabsToolSync.Failure

    /// An empty agent and workspace; each POST gets the next of `createdIDs` as its new tool's id.
    private final class Scripted: ElevenLabsToolSync.HTTP, @unchecked Sendable {
        private let lock = NSLock()
        private var createdIDs: [String]
        private(set) var paths: [String] = []

        init(createdIDs: [String]) { self.createdIDs = createdIDs }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let url = try XCTUnwrap(request.url)
            let body: JSONValue = lock.withLock {
                paths.append("\(request.httpMethod ?? "") \(url.path)")
                switch (request.httpMethod, url.path) {
                case ("GET", "/v1/convai/tools"): return .object(["tools": .array([]), "has_more": .bool(false)])
                case ("GET", _): return .object(["conversation_config": .object([:])])
                case ("POST", _): return .object(["id": .string(createdIDs.removeFirst())])
                default: return .object([:])
                }
            }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            return (try JSONEncoder().encode(body), try XCTUnwrap(response))
        }
    }

    private func apply(desired names: [String], createdIDs: [String]) async throws -> Scripted {
        let api = Scripted(createdIDs: createdIDs)
        let tools: [[String: JSONValue]] = names.map { ["type": .string("client"), "name": .string($0)] }
        let sync = ElevenLabsToolSync(http: api, desired: tools, catalogNames: Set(names))
        let plan = try await sync.plan(agentID: "agent_1", apiKey: "k")
        _ = try await sync.apply(plan, agentID: "agent_1", apiKey: "k")
        return api
    }

    func testACreatedToolWithoutAUsableIDIsUnreadable() async {
        do {
            _ = try await apply(desired: ["list_servers"], createdIDs: ["no spaces allowed"])
            XCTFail("applied")
        } catch {
            XCTAssertEqual(error as? Failure, .unreadable(.createTool))
        }
    }

    func testAnUnreadableIDAfterAToolWasCreatedIsAPartialApply() async {
        do {
            _ = try await apply(desired: ["list_servers", "list_sessions"], createdIDs: ["tool_1", ""])
            XCTFail("applied")
        } catch {
            XCTAssertEqual(error as? Failure, .partiallyApplied(.unreadable(.createTool), created: 1))
        }
    }

    func testCreatedToolsAreAttachedInPlanOrder() async throws {
        let api = try await apply(desired: ["list_servers", "list_sessions"], createdIDs: ["tool_1", "tool_2"])
        XCTAssertEqual(api.paths, [
            "GET /v1/convai/agents/agent_1", "GET /v1/convai/tools",
            "POST /v1/convai/tools", "POST /v1/convai/tools", "PATCH /v1/convai/agents/agent_1"
        ])
    }
}
