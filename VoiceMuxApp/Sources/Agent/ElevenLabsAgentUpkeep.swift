import Foundation

/// Keeps the user's ElevenLabs agent ready for check-ins without a trip to setup or the Agent Prompt page (user,
/// 2026-12-17: update the tools and opening line "without asking"). When a call starts, and only with the API key
/// saved in Settings, it reads the agent and the workspace's tools. If VoiceMux's tools differ it runs the setup's
/// tool sync, and if the first message isn't `{{remux_opening}}` it sets it, keeping the old message as the greeting
/// (`ElevenLabsCheckInOpening`), so an ordinary call still opens with it. It writes only what the reads show differs.
///
/// It runs beside the call and never holds it up: the call starts with the agent as it was, and a change applies
/// from the next one. One `agent.upkeep` log line per run says what it did, never the key, the agent ID or text.
@MainActor
final class ElevenLabsAgentUpkeep {
    /// What a run did.
    enum Outcome: Equatable {
        case inSync
        /// `replacedText`: the first message had words of its own, now the greeting.
        case updated(tools: Bool, firstMessage: Bool, replacedText: Bool)
        case skipped(why: String)
    }

    /// What a run reaches ElevenLabs with; tests give fakes.
    struct Dependencies {
        /// The saved key, or nil.
        var apiKey: () async throws -> String?
        /// Reads the agent's tools: nil when they match, else the write that makes them match.
        var toolSync: (_ agentID: String, _ key: String) async throws -> (() async throws -> Void)?
        var load: (_ agentID: String, _ key: String) async throws -> ElevenLabsAgentSettings
        /// Saves `firstMessage` over the agent as loaded; false when the agent changed meanwhile.
        var saveFirstMessage: (
            _ firstMessage: String, _ loaded: ElevenLabsAgentSettings, _ agentID: String, _ key: String
        ) async throws -> Bool
        /// Where the old first message is kept as the greeting.
        var keepGreeting: (_ greeting: String, _ agentID: String) -> Void
    }

    /// Off under tests: UI tests' agents are scripted and their ElevenLabs a fake that pages assert on, and unit
    /// tests make the root model's transports without wanting the keychain read.
    static let shared: ElevenLabsAgentUpkeep = {
        let environment = ProcessInfo.processInfo.environment
        let isTest = environment["VOICEMUX_UI_TESTING"] == "1" || environment["XCTestConfigurationFilePath"] != nil
        return ElevenLabsAgentUpkeep(dependencies: .live(ElevenLabsAccess.shared), isEnabled: !isTest)
    }()

    private let dependencies: Dependencies
    private let isEnabled: Bool
    private var running: Task<Outcome, Never>?

    init(dependencies: Dependencies, isEnabled: Bool = true) {
        self.dependencies = dependencies
        self.isEnabled = isEnabled
    }

    /// A call is starting with `agentID`: brings the agent up to date beside it, unless a run is under way.
    @discardableResult
    func callStarting(agentID: String) -> Task<Outcome, Never>? {
        guard isEnabled, running == nil else { return nil }
        let task = Task { [weak self] () -> Outcome in
            guard let self else { return .skipped(why: "gone") }
            let outcome = await run(agentID: agentID)
            Self.log(outcome)
            running = nil
            return outcome
        }
        running = task
        return task
    }

    func run(agentID: String) async -> Outcome {
        guard ElevenLabsToolSync.isValidID(agentID) else { return .skipped(why: "noAgent") }
        let key: String
        do {
            guard let saved = try await dependencies.apiKey(), !saved.isEmpty else { return .skipped(why: "noKey") }
            key = saved
        } catch {
            return .skipped(why: "keyUnreadable")
        }
        var tools = false
        do {
            if let sync = try await dependencies.toolSync(agentID, key) {
                try await sync()
                tools = true
            }
            let loaded = try await dependencies.load(agentID, key)
            let old = loaded.firstMessage.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !old.contains(ElevenLabsCheckInOpening.placeholder) else {
                return tools ? .updated(tools: true, firstMessage: false, replacedText: false) : .inSync
            }
            // Kept first: the app killed mid-save can't lose the user's message. Kept for a save that didn't
            // happen, it is never read, since only a first message of `{{remux_opening}}` uses the greeting.
            if !old.isEmpty { dependencies.keepGreeting(old, agentID) }
            guard try await dependencies.saveFirstMessage(ElevenLabsCheckInOpening.placeholder, loaded, agentID, key)
            else { return .skipped(why: "changedMeanwhile") }
            return .updated(tools: tools, firstMessage: true, replacedText: !old.isEmpty)
        } catch let failure as ElevenLabsToolSync.Failure {
            return .skipped(why: Self.reason(failure, afterTools: tools))
        } catch {
            return .skipped(why: tools ? "failedAfterTools" : "failed")
        }
    }

    /// The step and HTTP status, as the sync's own errors name them: never a body.
    private static func reason(_ failure: ElevenLabsToolSync.Failure, afterTools: Bool) -> String {
        let prefix = afterTools ? "afterTools." : ""
        return switch failure {
        case .http(let step, let status): "\(prefix)\(step.rawValue).\(status)"
        case .network(let step, _): "\(prefix)\(step.rawValue).network"
        case .unreadable(let step): "\(prefix)\(step.rawValue).unreadable"
        case .partiallyApplied: "\(prefix)partiallyApplied"
        default: "\(prefix)failed"
        }
    }

    private static func log(_ outcome: Outcome) {
        switch outcome {
        case .inSync:
            VoiceMuxLog.info(.agent, "agent.upkeep", ["result": "inSync"])
        case .updated(let tools, let firstMessage, let replacedText):
            VoiceMuxLog.info(.agent, "agent.upkeep", [
                "result": "updated", "tools": tools, "firstMessage": firstMessage, "replacedText": replacedText
            ])
        case .skipped(let why):
            VoiceMuxLog.info(.agent, "agent.upkeep", ["result": "skipped", "why": why])
        }
    }
}

extension ElevenLabsAgentUpkeep.Dependencies {
    /// The saved key and `api.elevenlabs.io`, with the setup's tool catalog.
    static func live(_ access: ElevenLabsAccess) -> Self {
        let client = access.agentClient
        return Self(
            apiKey: { try await access.keyStore.apiKey() },
            toolSync: { agentID, key in
                let sync = try ElevenLabsToolSync(
                    http: access.http, fullControl: AgentApprovalPolicy().fullControlEnabled
                )
                let plan = try await sync.plan(agentID: agentID, apiKey: key)
                guard !plan.isInSync else { return nil }
                return { _ = try await sync.apply(plan, agentID: agentID, apiKey: key) }
            },
            load: { agentID, key in try await client.load(agentID: agentID, apiKey: key) },
            saveFirstMessage: { firstMessage, loaded, agentID, key in
                let outcome = try await client.save(
                    prompt: loaded.prompt, firstMessage: firstMessage, over: loaded, agentID: agentID, apiKey: key
                )
                if case .saved = outcome { return true }
                return false
            },
            keepGreeting: { greeting, agentID in ElevenLabsCheckInOpening.setGreeting(greeting, agentID: agentID) }
        )
    }
}
