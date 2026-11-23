import Foundation

struct AgentConfiguration: Codable, Equatable, Sendable {
    var agentID: String
    var tokenEndpoint: URL?
    var voiceEnabled: Bool
    /// What approval cards call the agent's host MCP server ("mac-mini"). The ElevenLabs SDK names an MCP
    /// server only by an opaque id, so without this the cards say just "via host server". Nil when unset.
    var hostServerName: String? = nil

    /// `text` trimmed, or nil when nothing is left, as Settings stores the host server name.
    static func hostServerName(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// What Settings does to the stored app secret on save. `keep` leaves it untouched.
enum AgentSecretEdit: Equatable, Sendable {
    case keep
    case set(String)
    case clear
}

/// A token endpoint as typed in Settings. The token provider accepts only https, so Settings does too.
enum AgentEndpointInput: Equatable {
    case none
    case valid(URL)
    case invalid

    init(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            self = .none
            return
        }
        if let url = URL(string: trimmed), url.scheme?.lowercased() == "https", url.host?.isEmpty == false {
            self = .valid(url)
        } else {
            self = .invalid
        }
    }

    var url: URL? {
        if case .valid(let url) = self { return url }
        return nil
    }
}
