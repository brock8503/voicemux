#if DEBUG
import Foundation

/// Everything the app reads once per launch, put back for an in-process test's next launch (VoiceMuxAppTests).
/// XCUITest gets this for free from a new process; a hosted test launches `RootView` again in the same one.
///
/// A launch-time cache (a `static let`, or a static read once, from the environment, the launch arguments or
/// UserDefaults) is registered here or in `tools/test-reset-allowlist.txt` with its reason: `tools/lint` fails on
/// one that is in neither (`tools/check-test-reset`).
@MainActor enum TestReset {
    /// Registered caches, by the name `tools/check-test-reset` looks for: `<Type>.<member>`.
    static let registered = [
        "VoiceMuxProcessEnvironment.current",
        "SetupProgressStore.current",
        "TmuxWindowSplitMemory.current",
        "SimulatedTmuxInputProbe.shared",
        "SimulatedTmuxControlTransport.history",
        "SimulatedShellHistoryLog.shared",
        "SimulatedSessionChanges.shared",
        "VoiceMuxWorkspaceShell.hasCheckedFirstRun",
        "VoiceMuxRootModel.launchedForInProcessTests",
        "ComposerHistoryStore.shared",
        "GhosttyScrollFrameProbe.isEnabled",
        "ElevenLabsAccess.shared"
    ]

    /// Run before each in-process launch, after the test has set the process environment.
    static func all() {
        VoiceMuxProcessEnvironment.reloadForInProcessTests()
        SetupProgressStore.reloadForInProcessTests()
        TmuxWindowSplitMemory.reloadForInProcessTests()
        SimulatedTmuxInputProbe.shared.resetForInProcessTests()
        SimulatedTmuxControlTransport.resetForInProcessTests()
        SimulatedShellHistoryLog.shared.resetForInProcessTests()
        SimulatedSessionChanges.shared.resetForInProcessTests()
        VoiceMuxWorkspaceShell.hasCheckedFirstRun = false
        VoiceMuxRootModel.launchedForInProcessTests = nil
        ComposerHistoryStore.reloadForInProcessTests()
        GhosttyScrollFrameProbe.reloadForInProcessTests()
        ElevenLabsAccess.reloadForInProcessTests()
    }
}
#endif
