#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

/// The live agent JSON file, `{"agent_id": "...", "token_endpoint": "https://...", "app_secret": "..."}`, read
/// without any app types so the app and the UI tests (which compile this file) check it the same way.
enum LiveAgentConfigurationFile {
    struct Values: Equatable {
        let agentID: String
        /// Nil for a public agent, which the app connects to by its ID alone.
        let tokenEndpoint: URL?
        let appSecret: String?
    }

    /// The values `data` holds, or nil when it is not a JSON object with a non-empty `agent_id`. A
    /// `token_endpoint`, when present, must be an absolute URL; leave it out for a public agent. `app_secret`
    /// is optional.
    static func parse(_ data: Data) -> Values? {
        guard
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let agentID = (object["agent_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !agentID.isEmpty
        else {
            return nil
        }
        var endpoint: URL?
        if let raw = object["token_endpoint"] {
            guard
                let endpointText = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                !endpointText.isEmpty,
                let url = URL(string: endpointText),
                url.scheme != nil,
                url.host != nil
            else {
                return nil
            }
            endpoint = url
        }
        let secret = (object["app_secret"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return Values(agentID: agentID, tokenEndpoint: endpoint, appSecret: secret)
    }
}
#endif
