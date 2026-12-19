import Foundation

/// Whether each saved workspace's shown tmux window was split when it was last seen, kept across launches, so a
/// cold attach is sized as a reconnect's is (`TmuxScreenModel.carriedWindowIsSplit`): a window last seen zoomed
/// attaches at the zoomed pane's tall size, not at the rows shown and then tall, which resized the shown pane and
/// recaptured it as it first drew. A workspace never seen has no entry and attaches as split. Only the flag is
/// kept, by the workspace's id.
@MainActor final class TmuxWindowSplitMemory {
    static let defaultsKey = "tmux.windowSplit.byWorkspace"
    static let uiTestingSuiteName = "io.github.brock8503.voicemux.uitesting.tmuxWindowSplit"

    private let defaults: UserDefaults?
    private var entries: [String: Bool]
    /// Every workspace's flag in a UI test that gives one (`VOICEMUX_UI_TEST_TMUX_REMEMBERED_SPLIT`).
    private let seeded: Bool?

    /// Kept in `defaults`, or only in memory without them.
    init(defaults: UserDefaults?, seeded: Bool? = nil) {
        self.defaults = defaults
        self.seeded = seeded
        entries = defaults?.dictionary(forKey: Self.defaultsKey) as? [String: Bool] ?? [:]
    }

    func isSplit(workspaceID: SavedWorkspace.ID) -> Bool? {
        entries[workspaceID.uuidString] ?? seeded
    }

    func remember(_ isSplit: Bool, workspaceID: SavedWorkspace.ID) {
        guard entries[workspaceID.uuidString] != isSplit else { return }
        entries[workspaceID.uuidString] = isSplit
        defaults?.set(entries, forKey: Self.defaultsKey)
    }

    /// This launch's memory, made once. UI tests get their own suite, emptied at each launch, and every workspace's
    /// flag from `VOICEMUX_UI_TEST_TMUX_REMEMBERED_SPLIT` ("1" split, "0" zoomed) when it's set.
    #if DEBUG
    static var current: TmuxWindowSplitMemory {
        if let launched { return launched }
        let value = forLaunch(environment: VoiceMuxProcessEnvironment.current)
        launched = value
        return value
    }

    private static var launched: TmuxWindowSplitMemory?

    /// Made again on the next read, for an in-process test's new launch.
    static func reloadForInProcessTests() { launched = nil }
    #else
    static let current = forLaunch(environment: VoiceMuxProcessEnvironment.current)
    #endif

    static func forLaunch(environment: [String: String]) -> TmuxWindowSplitMemory {
#if DEBUG || VOICEMUX_LIVE_UI_TESTING
        if environment["VOICEMUX_UI_TESTING"] == "1", let suite = UserDefaults(suiteName: uiTestingSuiteName) {
            suite.removePersistentDomain(forName: uiTestingSuiteName)
            let seeded = environment["VOICEMUX_UI_TEST_TMUX_REMEMBERED_SPLIT"].flatMap { ["1": true, "0": false][$0] }
            return TmuxWindowSplitMemory(defaults: suite, seeded: seeded)
        }
#endif
        return TmuxWindowSplitMemory(defaults: .standard)
    }
}
