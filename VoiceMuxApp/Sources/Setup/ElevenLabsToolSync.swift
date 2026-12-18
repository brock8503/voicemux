import Foundation

/// Gives an ElevenLabs agent VoiceMux's client tools, as `scripts/sync_agent_tools.py` does: the setup wizard's Voice
/// step runs it with an API key the user types once, and the key is dropped when it ends.
///
/// The same endpoints, in the same order, under the same rules as the script:
/// - It reads the agent (`GET /v1/convai/agents/{id}`) and the workspace's client tools
///   (`GET /v1/convai/tools?types=client`, paged).
/// - It plans: catalog tools to create, to update, to adopt or attach as they are, and to detach.
/// - Only once the user has seen the plan and tapped Apply does it write. It POSTs or PATCHes the workspace tools,
///   then PATCHes the agent's `tool_ids`, and only after that drops legacy inline copies (`tools`). The two are never
///   sent together, so a failure between them leaves both copies rather than neither.
///
/// Only `type: client` tools named like a catalog tool are ever touched. Webhook, system, MCP and other client tools
/// are left as they are, and nothing is deleted: a removed tool is only detached. Unlike the script's default, an
/// unattached workspace tool with a catalog name is adopted (overwritten if it differs, and attached), as
/// `--adopt-existing` does: only VoiceMux writes those names, and the page shows it in the plan first.
///
/// The key goes only into the `xi-api-key` header of requests to `api.elevenlabs.io`, and redirects are refused so
/// it goes nowhere else. Errors name the step and the HTTP status, never a body, a tool's payload, the agent ID or
/// the key.
struct ElevenLabsToolSync: Sendable {
    /// Sends one request and returns its body and response. The app's refuses redirects (`URLSessionHTTP`).
    protocol HTTP: Sendable {
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
    }

    /// What a sync, or the agent editor, was doing when it failed. The page and the log say which.
    enum Step: String, Sendable, Equatable {
        case readAgent = "read_agent"
        case listTools = "list_tools"
        case createTool = "create_tool"
        case updateTool = "update_tool"
        case attachTools = "attach_tools"
        case dropInlineCopies = "drop_inline_copies"
        case checkAgent = "check_agent"
        case saveAgent = "save_agent"
        case restoreTools = "restore_tools"
        case enableLiveTranscripts = "enable_live_transcripts"

        var phrase: String {
            switch self {
            case .readAgent: return "Reading the agent"
            case .listTools: return "Listing the workspace's tools"
            case .createTool: return "Creating a tool"
            case .updateTool: return "Updating a tool"
            case .attachTools: return "Attaching the tools to the agent"
            case .dropInlineCopies: return "Removing the agent's old tool copies"
            case .checkAgent: return "Checking the agent for changes"
            case .saveAgent: return "Saving the agent"
            case .restoreTools: return "Putting back the agent's tools"
            case .enableLiveTranscripts: return "Turning on live transcripts"
            }
        }
    }

    indirect enum Failure: Error, Equatable, LocalizedError, CustomNSError {
        /// The agent ID isn't one ElevenLabs could have made (`[A-Za-z0-9_-]+`).
        case invalidAgentID
        /// ElevenLabs answered `status`.
        case http(Step, status: Int)
        /// The request didn't get an answer.
        case network(Step, URLError.Code)
        /// The answer wasn't what the step expects.
        case unreadable(Step)
        /// Two workspace tools share a catalog tool's name: which to keep is the user's call, in ElevenLabs.
        case duplicateWorkspaceTool
        /// A write failed after `created` tools were made. Running the sync again attaches them rather than making
        /// more, since they then have a catalog name.
        case partiallyApplied(Failure, created: Int)

        var errorDescription: String? {
            switch self {
            case .invalidAgentID:
                return "That isn't an Agent ID."
            case .http(let step, let status) where status == 401 || status == 403:
                return "\(step.phrase) failed: ElevenLabs refused the API key (HTTP \(status))."
            case .http(.readAgent, let status) where status == 404:
                return "\(Step.readAgent.phrase) failed: no agent has that ID (HTTP 404)."
            case .http(let step, let status):
                return "\(step.phrase) failed (HTTP \(status))."
            case .network(let step, _):
                return "\(step.phrase) failed: ElevenLabs couldn't be reached."
            case .unreadable(let step):
                return "\(step.phrase) failed: ElevenLabs sent an answer the app can't read."
            case .duplicateWorkspaceTool:
                return "Two tools in the ElevenLabs workspace have the same VoiceMux name. Delete one, then try again."
            case .partiallyApplied(let cause, _):
                return (cause.errorDescription ?? "The sync failed.") + " Try again to finish it."
            }
        }

        static var errorDomain: String { "VoiceMux.ElevenLabsToolSync" }

        /// The HTTP status where there is one, so the log's error code is it.
        var errorCode: Int {
            switch self {
            case .invalidAgentID: return 1
            case .http(_, let status): return status
            case .network(_, let code): return code.rawValue
            case .unreadable: return 2
            case .duplicateWorkspaceTool: return 3
            case .partiallyApplied(let cause, _): return cause.errorCode
            }
        }

        var errorUserInfo: [String: Any] { [NSLocalizedDescriptionKey: errorDescription ?? ""] }

        /// The step that failed, for the log; nil when none had started.
        var step: Step? {
            switch self {
            case .http(let step, _), .network(let step, _), .unreadable(let step): return step
            case .partiallyApplied(let cause, _): return cause.step
            case .invalidAgentID, .duplicateWorkspaceTool: return nil
            }
        }
    }

    /// What a sync would do, shown on the page before Apply. Names are catalog tool names, which are VoiceMux's own;
    /// no tool ids, and no payloads.
    struct Plan: Equatable, Sendable {
        /// The agent's name in ElevenLabs, when it has one.
        let agentName: String?
        /// New workspace tools, attached to the agent.
        let create: [String]
        /// Tools already attached whose definition changes.
        let update: [String]
        /// Unattached workspace tools with a catalog name that differ: overwritten, then attached.
        let adopt: [String]
        /// Unattached workspace tools with a catalog name that already match: attached as they are.
        let attach: [String]
        /// Attached catalog tools the catalog no longer has, and retired tools: detached, never deleted.
        let detach: [String]
        /// Catalog and retired tools the agent has as legacy inline copies, dropped once any replacements are attached.
        let dropInline: [String]
        /// Attached and already matching.
        let unchanged: [String]

        fileprivate let writes: [Write]
        fileprivate let patch: AgentPatch?
        /// The agent's client events with `tentative_user_transcript` added, nil when it has it already.
        let clientEvents: [JSONValue]?

        /// Nothing to write.
        var isInSync: Bool { writes.isEmpty && patch == nil && clientEvents == nil }

        /// What it would write, by count and VoiceMux's own tool names, for the log: never ids or payloads.
        var summary: String {
            let parts = [("create", create), ("update", update), ("adopt", adopt), ("attach", attach),
                         ("detach", detach), ("dropInline", dropInline)]
                .filter { !$0.1.isEmpty }
                .map { "\($0.0)=\($0.1.joined(separator: "+"))" }
            let events = clientEvents == nil ? [] : ["clientEvents"]
            let all = parts + events
            return all.isEmpty ? "inSync" : all.joined(separator: " ")
        }

        /// Whether the agent has the catalog tool `name` as read, attached or as a legacy inline copy, before any
        /// write: what a conversation starting now can call.
        func isOnAgent(_ name: String) -> Bool {
            update.contains(name) || unchanged.contains(name) || dropInline.contains(name)
        }
    }

    /// What an applied plan did.
    struct Report: Equatable, Sendable {
        let created: Int
        let updated: Int
        let attached: Int
        let detached: Int
    }

    fileprivate enum Write: Equatable, Sendable {
        case create(name: String, config: [String: JSONValue])
        case update(toolID: String, config: [String: JSONValue])
    }

    fileprivate enum Attachment: Equatable, Sendable {
        case existing(toolID: String)
        case created(name: String)
    }

    fileprivate struct AgentPatch: Equatable, Sendable {
        let keptIDs: [String]
        let attach: [Attachment]
        let changesIDs: Bool
        /// The inline tools to leave on the agent, when they change.
        let inline: [JSONValue]?
    }

    static let apiBase = URL(string: "https://api.elevenlabs.io")!
    static let pageSize = 100

    let http: any HTTP
    /// The catalog's client tools, as `VoiceMuxToolSchemaExport` exports them for the script's snapshots.
    let desired: [[String: JSONValue]]
    /// Every catalog tool name, full control's included: the tools the sync may touch.
    let catalogNames: Set<String>

    init(http: any HTTP, desired: [[String: JSONValue]], catalogNames: Set<String>) {
        self.http = http
        self.desired = desired
        self.catalogNames = catalogNames
    }

    /// The app's catalog: the full-control `tmux` tool only when `fullControl`.
    init(http: any HTTP = URLSessionHTTP(), fullControl: Bool) throws {
        let data = try VoiceMuxToolSchemaExport.elevenLabsClientTools(fullControl: fullControl)
        let tools = try JSONDecoder().decode([JSONValue].self, from: data).compactMap { value -> [String: JSONValue]? in
            if case .object(let object) = value { return object }
            return nil
        }
        self.init(
            http: http,
            desired: tools,
            catalogNames: Set(VoiceMuxToolCatalog.all(fullControl: true).map(\.name))
        )
    }

    static func isValidID(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    // MARK: Plan

    /// Reads the agent and the workspace's tools, and works out what a sync would write. Writes nothing.
    func plan(agentID: String, apiKey: String) async throws -> Plan {
        guard Self.isValidID(agentID) else { throw Failure.invalidAgentID }
        let agentData = try await request(.readAgent, "GET", "/v1/convai/agents/\(agentID)", apiKey)
        let agent = try object(.readAgent, agentData)
        let prompt = agent["conversation_config"]?.object?["agent"]?.object?["prompt"]?.object ?? [:]
        let toolIDs = prompt["tool_ids"]?.array?.compactMap(\.string) ?? []
        let inline = prompt["tools"]?.array ?? []
        let workspace = try await workspaceClientTools(apiKey: apiKey)

        let held = try held(toolIDs: toolIDs, inline: inline, workspace: workspace)
        var sorted = Sorted()
        for config in desired { sort(config, held: held, workspace: workspace, into: &sorted) }
        let removed = held.attached.filter { !sorted.desiredNames.contains($0.key) }
        let removedIDs = Set(removed.values).union(held.retired.keys)
        let detach = Set(removed.keys).union(held.retired.values).sorted()
        let dropInline = held.inlineCatalog.sorted()

        // Legacy inline copies go only once their replacements are attached; every catalog copy is replaced or,
        // gone from the catalog, dropped.
        let remainingInline = inline.filter { tool in
            guard let config = tool.object else { return true }
            return !isCatalogClient(config) && !isRetiredClient(config)
        }
        let inlineChanged = remainingInline.count != inline.count
        let changesIDs = !removedIDs.isEmpty || !sorted.attachments.isEmpty
        let patch = changesIDs || inlineChanged
            ? AgentPatch(
                keptIDs: toolIDs.filter { !removedIDs.contains($0) },
                attach: sorted.attachments,
                changesIDs: changesIDs,
                inline: inlineChanged ? remainingInline : nil
            )
            : nil
        return Plan(
            agentName: agent["name"]?.string,
            create: sorted.create, update: sorted.update, adopt: sorted.adopt, attach: sorted.attach, detach: detach,
            dropInline: dropInline, unchanged: sorted.unchanged, writes: sorted.writes, patch: patch,
            clientEvents: Self.clientEventsAddingLiveTranscripts(agent)
        )
    }

    // MARK: Apply

    /// Writes `plan`, made for `agentID` with this key. A failure after a tool was created is `partiallyApplied`.
    func apply(_ plan: Plan, agentID: String, apiKey: String) async throws -> Report {
        guard Self.isValidID(agentID) else { throw Failure.invalidAgentID }
        var created: [String: String] = [:]
        var updated = 0
        do {
            for write in plan.writes {
                try await perform(write, apiKey: apiKey, created: &created, updated: &updated)
            }
            if let patch = plan.patch { try await patchAgent(agentID, patch, created: created, apiKey: apiKey) }
            if let events = plan.clientEvents { try await setClientEvents(events, agentID: agentID, apiKey: apiKey) }
        } catch let failure as Failure where !created.isEmpty {
            throw Failure.partiallyApplied(failure, created: created.count)
        }
        return Report(
            created: created.count,
            updated: updated,
            attached: plan.patch?.attach.count ?? 0,
            detached: plan.detach.count
        )
    }

    // MARK: Requests

    private func workspaceClientTools(apiKey: String) async throws -> [String: [String: JSONValue]] {
        var tools: [String: [String: JSONValue]] = [:]
        var cursor: String?
        var seen: Set<String> = []
        while true {
            var query = "types=client&page_size=\(Self.pageSize)"
            if let cursor {
                guard let escaped = cursor.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
                    throw Failure.unreadable(.listTools)
                }
                query += "&cursor=\(escaped)"
            }
            let pageData = try await request(.listTools, "GET", "/v1/convai/tools?\(query)", apiKey)
            let page = try object(.listTools, pageData)
            for item in page["tools"]?.array ?? [] {
                guard let entry = item.object, let id = entry["id"]?.string else { continue }
                tools[id] = entry["tool_config"]?.object ?? [:]
            }
            guard page["has_more"] == .bool(true), let next = page["next_cursor"]?.string, !seen.contains(next) else {
                return tools
            }
            seen.insert(next)
            cursor = next
        }
    }

    private func request(
        _ step: Step, _ method: String, _ path: String, _ apiKey: String, body: JSONValue? = nil
    ) async throws -> Data {
        try await ElevenLabsAPI(http: http).send(step, method, path, apiKey, body: body)
    }

    private func object(_ step: Step, _ data: Data) throws -> [String: JSONValue] {
        try ElevenLabsAPI.object(step, data)
    }

    private func isCatalogClient(_ config: [String: JSONValue]) -> Bool {
        guard config["type"] == .string("client"), let name = config["name"]?.string else { return false }
        return catalogNames.contains(name)
    }

    private static func promptPatch(_ prompt: [String: JSONValue]) -> JSONValue {
        .object(["conversation_config": .object(["agent": .object(["prompt": .object(prompt)])])])
    }

    /// Whether `actual` has every field `desired` sets, as it sets it; fields the server adds are ignored, and so are
    /// nulls inside `parameters`, which the server fills in.
    static func sameTool(_ desired: [String: JSONValue], _ actual: [String: JSONValue]) -> Bool {
        desired.allSatisfy { key, value in
            key == "parameters"
                ? stripNulls(actual[key] ?? .null) == stripNulls(value)
                : actual[key] == value
        }
    }

    static func stripNulls(_ value: JSONValue) -> JSONValue {
        switch value {
        case .object(let object):
            return .object(object.filter { $0.value != .null }.mapValues(stripNulls))
        case .array(let array):
            return .array(array.map(stripNulls))
        default:
            return value
        }
    }
}

/// The steps of `plan`, what the agent and the workspace hold and where each catalog tool goes, and of `apply`.
extension ElevenLabsToolSync {
    /// The catalog tools the agent has attached and inline, and the workspace's, each by name.
    fileprivate struct Held {
        var attached: [String: String] = [:]
        var inlineCatalog: Set<String> = []
        var byName: [String: String] = [:]
        /// Attached tools the app has retired, by id: every copy is detached, however many share the name.
        var retired: [String: String] = [:]
    }

    /// The plan's lists so far, and the names the catalog wants.
    fileprivate struct Sorted {
        var create: [String] = [], update: [String] = [], adopt: [String] = [], attach: [String] = []
        var unchanged: [String] = []
        var writes: [Write] = []
        var attachments: [Attachment] = []
        var desiredNames: Set<String> = []
    }

    fileprivate func held(
        toolIDs: [String], inline: [JSONValue], workspace: [String: [String: JSONValue]]
    ) throws -> Held {
        var held = Held()
        for id in toolIDs {
            guard let config = workspace[id], let name = config["name"]?.string else { continue }
            if isCatalogClient(config) { held.attached[name] = id }
            if isRetiredClient(config) { held.retired[id] = name }
        }
        for tool in inline {
            guard let config = tool.object, let name = config["name"]?.string else { continue }
            if isCatalogClient(config) || isRetiredClient(config) { held.inlineCatalog.insert(name) }
        }
        for (id, config) in workspace where isCatalogClient(config) {
            guard let name = config["name"]?.string else { continue }
            guard held.byName[name] == nil else { throw Failure.duplicateWorkspaceTool }
            held.byName[name] = id
        }
        return held
    }

    /// Attached tools are left or updated; a workspace tool with the name is attached or adopted; else it's created.
    fileprivate func sort(
        _ config: [String: JSONValue], held: Held, workspace: [String: [String: JSONValue]], into sorted: inout Sorted
    ) {
        guard let name = config["name"]?.string else { return }
        sorted.desiredNames.insert(name)
        if let id = held.attached[name] {
            if Self.sameTool(config, workspace[id] ?? [:]) {
                if !held.inlineCatalog.contains(name) { sorted.unchanged.append(name) }
            } else {
                sorted.update.append(name)
                sorted.writes.append(.update(toolID: id, config: config))
            }
        } else if let id = held.byName[name] {
            if Self.sameTool(config, workspace[id] ?? [:]) {
                sorted.attach.append(name)
            } else {
                sorted.adopt.append(name)
                sorted.writes.append(.update(toolID: id, config: config))
            }
            sorted.attachments.append(.existing(toolID: id))
        } else {
            sorted.create.append(name)
            sorted.writes.append(.create(name: name, config: config))
            sorted.attachments.append(.created(name: name))
        }
    }

    /// Updates a workspace tool, or creates one and keeps its new id by name.
    fileprivate func perform(_ write: Write, apiKey: String, created: inout [String: String], updated: inout Int)
        async throws {
        switch write {
        case .update(let toolID, let config):
            guard Self.isValidID(toolID) else { throw Failure.unreadable(.updateTool) }
            _ = try await request(.updateTool, "PATCH", "/v1/convai/tools/\(toolID)", apiKey,
                                  body: .object(["tool_config": .object(config)]))
            updated += 1
        case .create(let name, let config):
            let answerData = try await request(
                .createTool, "POST", "/v1/convai/tools", apiKey, body: .object(["tool_config": .object(config)])
            )
            let answer = try object(.createTool, answerData)
            guard let id = answer["id"]?.string, Self.isValidID(id) else { throw Failure.unreadable(.createTool) }
            created[name] = id
        }
    }

    /// Sets the agent's tool ids, then, on their own, its inline tools.
    fileprivate func patchAgent(_ agentID: String, _ patch: AgentPatch, created: [String: String], apiKey: String)
        async throws {
        if patch.changesIDs {
            var ids = patch.keptIDs
            for attachment in patch.attach {
                switch attachment {
                case .existing(let id): ids.append(id)
                case .created(let name):
                    guard let id = created[name] else { throw Failure.unreadable(.createTool) }
                    ids.append(id)
                }
            }
            _ = try await request(.attachTools, "PATCH", "/v1/convai/agents/\(agentID)", apiKey,
                                  body: Self.promptPatch(["tool_ids": .array(ids.map(JSONValue.string))]))
        }
        if let inline = patch.inline {
            _ = try await request(.dropInlineCopies, "PATCH", "/v1/convai/agents/\(agentID)", apiKey,
                                  body: Self.promptPatch(["tools": .array(inline)]))
        }
    }
}

private extension JSONValue {
    var object: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    var array: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    var string: String? {
        if case .string(let value) = self { return value }
        return nil
    }
}
