import Foundation

struct AgentConfiguration: Codable, Equatable, Sendable {
    var agentID: String
    var tokenEndpoint: URL?
    var voiceEnabled: Bool
}
