import Foundation

struct AgentConversationCredentials: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let token: String
    let signedURL: String?

    var description: String {
        "AgentConversationCredentials(token: <redacted>, signedURL: \(signedURL == nil ? "nil" : "<redacted>"))"
    }
    var debugDescription: String { description }
}

/// Refuses every redirect so the bearer secret is never forwarded to another location.
private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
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
        guard endpoint.scheme?.lowercased() == "https" else {
            throw AgentConfigurationError.tokenRequestFailed(.notHTTPS)
        }
        var request = URLRequest(url: endpoint)
        request.timeoutInterval = 15
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let appSecret {
            request.setValue("Bearer \(appSecret)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try? JSONEncoder().encode(["agent_id": configuration.agentID])

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: NoRedirectDelegate())
        } catch {
            // The user's line is the same for no network, a timeout or a captive portal's broken TLS: the log tells
            // them apart, by the error's domain and code only.
            VoiceMuxLog.error(.agent, "token.unreachable", error: error)
            throw AgentConfigurationError.tokenRequestFailed(.unreachable)
        }
        guard let status = (response as? HTTPURLResponse)?.statusCode else {
            throw AgentConfigurationError.tokenRequestFailed(.unreachable)
        }
        guard status == 200 else {
            throw AgentConfigurationError.tokenRequestFailed(AgentTokenFailure(status: status))
        }
        struct Payload: Decodable {
            let token: String?
            let signedURL: String?
            enum CodingKeys: String, CodingKey { case token, signedURL = "signed_url" }
        }
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data),
              let token = payload.token, !token.isEmpty else {
            throw AgentConfigurationError.tokenRequestFailed(.noToken)
        }
        let signed = payload.signedURL.flatMap { $0.isEmpty ? nil : $0 }
        return AgentConversationCredentials(token: token, signedURL: signed)
    }
}
