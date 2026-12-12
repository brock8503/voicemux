import Foundation

/// How the live SSH tests launch the app.
enum LiveSSHLaunch {
    /// Launch arguments (the defaults' argument domain) that open the app on Home as a returning user's would. A
    /// fresh simulator otherwise opens on the first-run wizard over Home. Both are needed: `setup.launchedBefore`
    /// alone resumes the wizard at Welcome (`SetupProgressStore.firstRunFinishedKey`,
    /// `SetupPriorUse.launchedBeforeKey`).
    static let skipsFirstRun = ["-setup.firstRun.finished", "YES", "-setup.launchedBefore", "YES"]
}
