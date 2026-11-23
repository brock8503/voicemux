#if DEBUG || REMUX_LIVE_UI_TESTING
import Foundation

/// The live agent JSON file, `{"agent_id": "...", "token_endpoint": "https://...", "app_secret": "..."}`, read
/// without any app types so the app and the UI tests (which compile this file) check it the same way.
enum LiveAgentConfigurationFile {
    struct Values: Equatable {
        let agentID: String
        let tokenEndpoint: URL
        let appSecret: String?
    }

    /// The values `data` holds, or nil when it is not a JSON object with a non-empty `agent_id` and a
    /// `token_endpoint` that is an absolute URL. `app_secret` is optional.
    static func parse(_ data: Data) -> Values? {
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
        return Values(agentID: agentID, tokenEndpoint: endpoint, appSecret: secret)
    }
}
#endif
