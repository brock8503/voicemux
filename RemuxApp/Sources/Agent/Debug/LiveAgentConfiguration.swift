#if DEBUG || REMUX_LIVE_UI_TESTING
import Foundation

/// The agent the opt-in live end-to-end tests talk to, read from the JSON file `REMUX_LIVE_AGENT_CONFIG` names:
/// `{"agent_id": "...", "token_endpoint": "https://...", "app_secret": "..."}`.
///
/// The credentials only ever live in the `InMemoryAgentCredentialStore` the app is given; they are never
/// written to the Keychain, UserDefaults or disk, and never logged. `REMUX_LIVE_AGENT_TOKEN_ENDPOINT`
/// replaces the endpoint (the voice failure test points it at a closed port).
enum LiveAgentConfiguration {
    static let fileEnvironmentKey = "REMUX_LIVE_AGENT_CONFIG"
    static let tokenEndpointOverrideKey = "REMUX_LIVE_AGENT_TOKEN_ENDPOINT"

    /// The configuration and app secret `data` describes, or nil when it is not a JSON object with a
    /// non-empty `agent_id` and a `token_endpoint` that is a URL. `app_secret` is optional.
    static func parse(_ data: Data) -> (configuration: AgentConfiguration, appSecret: String?)? {
        guard
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let agentID = (object["agent_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !agentID.isEmpty,
            let endpointText = (object["token_endpoint"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !endpointText.isEmpty,
            let endpoint = URL(string: endpointText),
            endpoint.scheme != nil,
            endpoint.host != nil
        else {
            return nil
        }
        let secret = (object["app_secret"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return (AgentConfiguration(agentID: agentID, tokenEndpoint: endpoint, voiceEnabled: true), secret)
    }

    /// The store for the configuration `environment` names, or nil without one (or when it can't be read).
    static func credentialStore(environment: [String: String]) -> InMemoryAgentCredentialStore? {
        guard
            let path = environment[fileEnvironmentKey], !path.isEmpty,
            let data = FileManager.default.contents(atPath: path),
            var parsed = parse(data)
        else {
            return nil
        }
        if let override = environment[tokenEndpointOverrideKey], let url = URL(string: override), !override.isEmpty {
            parsed.configuration.tokenEndpoint = url
        }
        return InMemoryAgentCredentialStore(configuration: parsed.configuration, appSecret: parsed.appSecret)
    }
}
#endif
