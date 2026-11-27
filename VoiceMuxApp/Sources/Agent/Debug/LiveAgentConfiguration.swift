#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

/// The agent the opt-in live end-to-end tests talk to, read from the JSON file `VOICEMUX_LIVE_AGENT_CONFIG` names:
/// `{"agent_id": "...", "token_endpoint": "https://...", "app_secret": "..."}`.
///
/// The credentials only ever live in the `InMemoryAgentCredentialStore` the app is given; they are never
/// written to the Keychain, UserDefaults or disk, and never logged. `VOICEMUX_LIVE_AGENT_TOKEN_ENDPOINT`
/// replaces the endpoint (the voice failure test points it at a closed port).
enum LiveAgentConfiguration {
    static let fileEnvironmentKey = "VOICEMUX_LIVE_AGENT_CONFIG"
    static let tokenEndpointOverrideKey = "VOICEMUX_LIVE_AGENT_TOKEN_ENDPOINT"

    /// The configuration and app secret `data` describes; see `LiveAgentConfigurationFile.parse`.
    static func parse(_ data: Data) -> (configuration: AgentConfiguration, appSecret: String?)? {
        guard let values = LiveAgentConfigurationFile.parse(data) else { return nil }
        return (AgentConfiguration(agentID: values.agentID, tokenEndpoint: values.tokenEndpoint, voiceEnabled: true), values.appSecret)
    }

    /// The store for the configuration `environment` names, or nil when it names none. When it names a file
    /// that is missing or malformed the store is empty (no agent, so the conversation fails to start), never
    /// the Keychain's agent: a run that asked for the live agent must not quietly use another one.
    static func credentialStore(environment: [String: String]) -> InMemoryAgentCredentialStore? {
        guard let path = environment[fileEnvironmentKey], !path.isEmpty else { return nil }
        guard
            let data = FileManager.default.contents(atPath: path),
            var parsed = parse(data)
        else {
            return InMemoryAgentCredentialStore()
        }
        if let override = environment[tokenEndpointOverrideKey], !override.isEmpty, let url = URL(string: override) {
            parsed.configuration.tokenEndpoint = url
        }
        return InMemoryAgentCredentialStore(configuration: parsed.configuration, appSecret: parsed.appSecret)
    }
}
#endif
