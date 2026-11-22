import Foundation

struct AgentConversationCredentials: Equatable, Sendable {
    let token: String
    let signedURL: String?
}

/// Fetches a conversation token from the configured token endpoint. Never logs the token, signed URL or secret.
struct AgentTokenProvider: Sendable {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func token(for configuration: AgentConfiguration, appSecret: String?) async throws -> String {
        try await credentials(for: configuration, appSecret: appSecret).token
    }

    func credentials(
        for configuration: AgentConfiguration,
        appSecret: String?
    ) async throws -> AgentConversationCredentials {
        guard let endpoint = configuration.tokenEndpoint else {
            throw AgentConfigurationError.missingAgent
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let appSecret {
            request.setValue("Bearer \(appSecret)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try? JSONEncoder().encode(["agent_id": configuration.agentID])

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw AgentConfigurationError.tokenRequestFailed(status: nil)
        }
        let status = (response as? HTTPURLResponse)?.statusCode
        guard status == 200 else {
            throw AgentConfigurationError.tokenRequestFailed(status: status)
        }
        struct Payload: Decodable {
            let token: String?
            let signedURL: String?
            enum CodingKeys: String, CodingKey { case token, signedURL = "signed_url" }
        }
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data),
              let token = payload.token, !token.isEmpty else {
            throw AgentConfigurationError.tokenRequestFailed(status: status)
        }
        let signed = payload.signedURL.flatMap { $0.isEmpty ? nil : $0 }
        return AgentConversationCredentials(token: token, signedURL: signed)
    }
}
