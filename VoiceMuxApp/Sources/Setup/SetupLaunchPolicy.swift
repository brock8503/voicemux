import Foundation

/// Whether this launch shows the first-run wizard, and where it starts.
enum SetupLaunchPolicy {
    enum Start: Equatable {
        case welcome
        case step(SetupStepID)
        case focused(SetupFocus)
    }

    /// In order:
    /// 1. UI tests see only what a `VOICEMUX_UI_TEST_SETUP*` variable asks for.
    /// 2. A finished first run shows nothing.
    /// 3. A first run cut short resumes at its first step without an outcome.
    /// 4. Someone who has servers, or has used the app before, isn't shown it; the caller marks it finished.
    /// 5. Otherwise, Welcome.
    static func start(
        environment: [String: String],
        isFirstRunFinished: Bool,
        hasServers: Bool,
        hasPriorUse: Bool,
        outcomes: [SetupStepID: SetupOutcome]
    ) -> Start? {
#if DEBUG || VOICEMUX_LIVE_UI_TESTING
        if environment["VOICEMUX_UI_TESTING"] == "1" {
            if let focus = environment["VOICEMUX_UI_TEST_SETUP_FOCUSED"].flatMap(SetupFocus.init(rawValue:)) {
                return .focused(focus)
            }
            if let step = environment["VOICEMUX_UI_TEST_SETUP_START"].flatMap(SetupStepID.init(rawValue:)) {
                return .step(step)
            }
            return environment["VOICEMUX_UI_TEST_SETUP"] == "firstLaunch" ? .welcome : nil
        }
#endif
        guard !isFirstRunFinished else { return nil }
        if !outcomes.isEmpty {
            return SetupStepID.fullOrder.first { outcomes[$0] == nil }.map(Start.step)
        }
        guard !hasServers, !hasPriorUse else { return nil }
        return .welcome
    }
}

/// Whether someone used the app before this launch: a launch since setup existed, or a file an earlier build wrote
/// only when it was used. Logs don't count: every launch writes them.
enum SetupPriorUse {
    static let launchedBeforeKey = "setup.launchedBefore"
    /// In `ApplicationStorage.voicemuxRoot()`: settings changed, a server or key added, shortcuts kept, a host trusted.
    static let fileNames = [
        "terminal-settings.json", "servers.json", "ssh-identities.json", "shortcuts.json", "trusted-hosts.json",
    ]

    /// Read before this launch writes anything.
    static func detect(storageRoot: URL, composerHistoryFile: URL, defaults: UserDefaults) -> Bool {
        if defaults.bool(forKey: launchedBeforeKey) { return true }
        let fileManager = FileManager.default
        let files = fileNames.map { storageRoot.appendingPathComponent($0) } + [composerHistoryFile]
        return files.contains { fileManager.fileExists(atPath: $0.path) }
    }

    /// Set after the first-launch decision, every launch.
    static func markLaunched(defaults: UserDefaults) {
        defaults.set(true, forKey: launchedBeforeKey)
    }
}
