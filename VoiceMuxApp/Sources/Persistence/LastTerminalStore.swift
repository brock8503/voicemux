import CryptoKit
import Foundation

/// The terminal that was in front when the app last went to the background: its saved server, backend and session,
/// kept so a launch after iOS killed the app there opens it again. The session's name is kept only as its SHA-256,
/// so no name reaches the disk.
struct LastTerminal: Codable, Equatable, Sendable {
    let serverID: SavedServer.ID
    let backend: SessionBackend
    let sessionDigest: String
    /// The terminal's theme, so a launch that reopens it looks like it from the first frame. Nil in one kept before
    /// themes were kept.
    let theme: TerminalTheme?

    init(_ workspace: SavedWorkspace, theme: TerminalTheme? = nil) {
        serverID = workspace.serverID
        backend = workspace.backend
        sessionDigest = Self.digest(workspace.sessionName)
        self.theme = theme
    }

    /// The saved session this was: the same server, backend and name. A workspace's id isn't kept, since a UI test's
    /// library is made again, with new ids, each launch.
    func matches(_ workspace: SavedWorkspace) -> Bool {
        workspace.serverID == serverID && workspace.backend == backend
            && Self.digest(workspace.sessionName) == sessionDigest
    }

    private static func digest(_ name: String) -> String {
        SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Where `LastTerminal` is kept: one value in a `UserDefaults`.
struct LastTerminalStore: @unchecked Sendable {
    static let key = "voicemux.lastTerminal"

    /// The app's own. A unit test's has none, so models made by different tests can't reopen each other's sessions;
    /// a UI test's starts empty unless the test relaunches to read it back (`VOICEMUX_UI_TEST_REOPEN=keep`).
    static let app: LastTerminalStore? = {
        let store = LastTerminalStore(defaults: .standard)
#if DEBUG || VOICEMUX_LIVE_UI_TESTING
        let environment = VoiceMuxProcessEnvironment.current
        if environment["XCTestConfigurationFilePath"] != nil { return nil }
        if environment["VOICEMUX_UI_TESTING"] == "1", environment["VOICEMUX_UI_TEST_REOPEN"] != "keep" {
            store.remember(nil)
        }
#endif
        return store
    }()

    let defaults: UserDefaults

    /// Keeps `terminal`, or forgets the one kept when it's nil.
    func remember(_ terminal: LastTerminal?) {
        guard let terminal, let data = try? JSONEncoder().encode(terminal) else {
            defaults.removeObject(forKey: Self.key)
            return
        }
        defaults.set(data, forKey: Self.key)
    }

    /// The kept terminal, left kept for the reopen: launch reads it to look like the terminal before the library loads.
    func peek() -> LastTerminal? {
        guard let data = defaults.data(forKey: Self.key) else { return nil }
        return try? JSONDecoder().decode(LastTerminal.self, from: data)
    }

    /// The kept terminal, forgotten as it is read, so a reopen that goes wrong isn't tried again.
    func take() -> LastTerminal? {
        defer { defaults.removeObject(forKey: Self.key) }
        return peek()
    }
}
