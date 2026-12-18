import Foundation

/// Keeps the user's ElevenLabs agent ready for check-ins without a trip to setup or the Agent Prompt page (user,
/// 2026-12-17: update the tools and opening line "without asking"). When a call starts, and only with the API key
/// saved in Settings, it reads the agent and the workspace's tools. If VoiceMux's tools differ it runs the setup's
/// tool sync, and if the first message isn't `{{remux_opening}}` it sets it, keeping the old message as the greeting
/// (`ElevenLabsCheckInOpening`), so an ordinary call still opens with it. It writes only what the reads show differs.
///
/// It runs beside the call and never holds it up: the call starts with the agent as it was, and a change applies
/// from the next one. One `agent.upkeep` log line per run says what it did, never the key, the agent ID or text.
///
/// The read also says whether this call has `schedule_check_in` (`CheckInTool`), which `AgentCheckInToolHint` tells
/// the call, so the agent never promises a check-in it can't schedule.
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
        /// Reads the agent's tools: whether it has `schedule_check_in` now, and the write that makes them match.
        var toolSync: (_ agentID: String, _ key: String) async throws -> ToolCheck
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

    /// Whether the call starting now can schedule a check-in, as the run beside it found.
    enum CheckInTool: String, Equatable {
        /// The agent had `schedule_check_in` as read.
        case onCall
        /// It didn't, and the run attached it: the next call has it.
        case nextCall
        /// No key is saved, so the tools are never synced.
        case noKey
        /// Off, no agent, or a read or write failed.
        case unknown
    }

    /// What the read of the agent's tools found.
    struct ToolCheck {
        /// `schedule_check_in` was on the agent as read, so the call starting now has it.
        var hasCheckIn: Bool
        /// What a sync would write, for the log (`ElevenLabsToolSync.Plan.summary`).
        var plan = "inSync"
        /// The write that makes the tools match, answering the agent as read again after it; nil when they match.
        var sync: (() async throws -> ToolCheck)?
    }

    private let dependencies: Dependencies
    private let isEnabled: Bool
    private var running: Task<Outcome, Never>?
    /// What the last run found; unknown until one has.
    private var checkInTool = CheckInTool.unknown
    /// The last run's plan, and what was left to write when the agent was read again after its sync, for the log.
    private var toolPlans: (plan: String, after: String?) = ("none", nil)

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
            Self.log(outcome, checkInTool: checkInTool, plans: toolPlans)
            running = nil
            return outcome
        }
        running = task
        return task
    }

    /// Whether the call that just started can schedule a check-in, once the run beside it has read the agent.
    func callCheckInTool() async -> CheckInTool {
        guard isEnabled else { return .unknown }
        if let running { _ = await running.value }
        return checkInTool
    }

    func run(agentID: String) async -> Outcome {
        checkInTool = .unknown
        toolPlans = ("none", nil)
        guard ElevenLabsToolSync.isValidID(agentID) else { return .skipped(why: "noAgent") }
        let key: String
        do {
            guard let saved = try await dependencies.apiKey(), !saved.isEmpty else {
                checkInTool = .noKey
                return .skipped(why: "noKey")
            }
            key = saved
        } catch {
            return .skipped(why: "keyUnreadable")
        }
        var tools = false
        do {
            tools = try await syncTools(agentID: agentID, key: key)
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

    /// Brings the tools up to date, noting whether this call or the next has `schedule_check_in`: true when it wrote.
    /// The agent is read again after a write: what is still left to write is a write that didn't stick.
    private func syncTools(agentID: String, key: String) async throws -> Bool {
        let check = try await dependencies.toolSync(agentID, key)
        toolPlans = (check.plan, nil)
        if check.hasCheckIn { checkInTool = .onCall }
        guard let sync = check.sync else { return false }
        let after = try await sync()
        toolPlans.after = after.plan
        if !check.hasCheckIn, after.hasCheckIn { checkInTool = .nextCall }
        return true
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

    /// `checkInTool`: whether this call can schedule a check-in. `appliesNextCall`: the tools changed, which the
    /// call already under way doesn't see. `plan`: what the tool sync found to write, by VoiceMux's tool names;
    /// `afterSync`: what was still left once written, `inSync` unless a write didn't stick.
    private static func log(_ outcome: Outcome, checkInTool: CheckInTool, plans: (plan: String, after: String?)) {
        let after = plans.after ?? "-"
        switch outcome {
        case .inSync:
            VoiceMuxLog.info(.agent, "agent.upkeep", [
                "result": "inSync", "checkInTool": checkInTool.rawValue, "plan": plans.plan
            ])
        case .updated(let tools, let firstMessage, let replacedText):
            VoiceMuxLog.info(.agent, "agent.upkeep", [
                "result": "updated", "tools": tools, "firstMessage": firstMessage, "replacedText": replacedText,
                "checkInTool": checkInTool.rawValue, "appliesNextCall": tools, "plan": plans.plan, "afterSync": after
            ])
        case .skipped(let why):
            VoiceMuxLog.info(.agent, "agent.upkeep", [
                "result": "skipped", "why": why, "checkInTool": checkInTool.rawValue, "plan": plans.plan,
                "afterSync": after
            ])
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
                let check = ElevenLabsAgentUpkeep.ToolCheck(
                    hasCheckIn: plan.isOnAgent(AgentCheckIn.scheduleName), plan: plan.summary
                )
                guard !plan.isInSync else { return check }
                return ElevenLabsAgentUpkeep.ToolCheck(hasCheckIn: check.hasCheckIn, plan: check.plan) {
                    _ = try await sync.apply(plan, agentID: agentID, apiKey: key)
                    let again = try await sync.plan(agentID: agentID, apiKey: key)
                    return ElevenLabsAgentUpkeep.ToolCheck(
                        hasCheckIn: again.isOnAgent(AgentCheckIn.scheduleName), plan: again.summary
                    )
                }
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
