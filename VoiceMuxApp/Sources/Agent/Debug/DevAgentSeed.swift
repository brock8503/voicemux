#if DEBUG
import Foundation

/// Debug builds only: `VOICEMUX_DEV_AGENT_ID` names a public ElevenLabs agent to use when Settings has none yet,
/// so a developer can try a test agent without typing it on the simulator. Launch once with
/// `SIMCTL_CHILD_VOICEMUX_DEV_AGENT_ID=<id> xcrun simctl launch booted io.github.brock8503.voicemux`; the first load saves it to
/// the base store, so later launches from the home screen keep it. A configuration already in Settings wins.
actor DevAgentSeededCredentialStore: AgentCredentialStore {
    static let environmentKey = "VOICEMUX_DEV_AGENT_ID"

    private let base: any AgentCredentialStore
    private let agentID: String

    init(base: any AgentCredentialStore, agentID: String) {
        self.base = base
        self.agentID = agentID
    }

    /// `base` wrapped with the agent `environment` names, or `base` itself when it names none.
    static func wrap(_ base: any AgentCredentialStore, environment: [String: String]) -> any AgentCredentialStore {
        guard
            let id = environment[environmentKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
            !id.isEmpty,
            id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" })
        else {
            return base
        }
        return DevAgentSeededCredentialStore(base: base, agentID: id)
    }

    func loadConfiguration() async throws -> AgentConfiguration? {
        if let existing = try await base.loadConfiguration() { return existing }
        let seeded = AgentConfiguration(agentID: agentID, tokenEndpoint: nil, voiceEnabled: true)
        try await base.save(seeded, appSecret: nil)
        return seeded
    }

    func save(_ configuration: AgentConfiguration, appSecret: String?) async throws {
        try await base.save(configuration, appSecret: appSecret)
    }

    func appSecret() async throws -> String? {
        try await base.appSecret()
    }
}
#endif
