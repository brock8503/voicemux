import Foundation

struct SavedServer: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    var displayName: String
    var host: String
    var port: Int
    var username: String
    var identityID: SSHIdentity.ID
    var tmuxExecutablePath: String?
    /// Whether the server's `@voicemux-*` tmux options apply to its sessions. On unless the server opts out.
    var usesTmuxConfig: Bool
    /// Whether a test build sends its log and, when asked, a screenshot to this server (`DebugShare`). Off unless set.
    var sharesDebugInfo: Bool

    init(
        id: UUID = UUID(),
        displayName: String,
        host: String,
        port: Int = 22,
        username: String,
        identityID: SSHIdentity.ID,
        tmuxExecutablePath: String? = nil,
        usesTmuxConfig: Bool = true,
        sharesDebugInfo: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.host = host
        self.port = port
        self.username = username
        self.identityID = identityID
        self.tmuxExecutablePath = tmuxExecutablePath
        self.usesTmuxConfig = usesTmuxConfig
        self.sharesDebugInfo = sharesDebugInfo
    }

    private enum CodingKeys: String, CodingKey {
        case id, displayName, host, port, username, identityID, tmuxExecutablePath, usesTmuxConfig, sharesDebugInfo
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        displayName = try container.decode(String.self, forKey: .displayName)
        host = try container.decode(String.self, forKey: .host)
        port = try container.decode(Int.self, forKey: .port)
        username = try container.decode(String.self, forKey: .username)
        identityID = try container.decode(SSHIdentity.ID.self, forKey: .identityID)
        tmuxExecutablePath = try container.decodeIfPresent(String.self, forKey: .tmuxExecutablePath)
        usesTmuxConfig = try container.decodeIfPresent(Bool.self, forKey: .usesTmuxConfig) ?? true
        sharesDebugInfo = try container.decodeIfPresent(Bool.self, forKey: .sharesDebugInfo) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(displayName, forKey: .displayName)
        try container.encode(host, forKey: .host)
        try container.encode(port, forKey: .port)
        try container.encode(username, forKey: .username)
        try container.encode(identityID, forKey: .identityID)
        try container.encodeIfPresent(tmuxExecutablePath, forKey: .tmuxExecutablePath)
        try container.encode(usesTmuxConfig, forKey: .usesTmuxConfig)
        try container.encode(sharesDebugInfo, forKey: .sharesDebugInfo)
    }
}
