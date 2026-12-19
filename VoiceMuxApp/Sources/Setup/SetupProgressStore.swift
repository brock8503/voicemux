import Foundation

/// What setup has done, kept across launches: whether the first run is over, and each step's last outcome.
@MainActor final class SetupProgressStore {
    static let firstRunFinishedKey = "setup.firstRun.finished"
    static let firstRunStartedKey = "setup.firstRun.started"
    static let uiTestingSuiteName = "io.github.brock8503.voicemux.uitesting.setup"

    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    var isFirstRunFinished: Bool {
        get { defaults.bool(forKey: Self.firstRunFinishedKey) }
        set { defaults.set(newValue, forKey: Self.firstRunFinishedKey) }
    }

    /// Set once the first run shows, so a launch after it was cut short carries on with it.
    var isFirstRunStarted: Bool {
        get { defaults.bool(forKey: Self.firstRunStartedKey) }
        set { defaults.set(newValue, forKey: Self.firstRunStartedKey) }
    }

    func outcome(_ id: SetupStepID) -> SetupOutcome? {
        defaults.string(forKey: Self.outcomeKey(id)).flatMap(SetupOutcome.init(rawValue:))
    }

    func record(_ outcome: SetupOutcome, for id: SetupStepID) {
        defaults.set(outcome.rawValue, forKey: Self.outcomeKey(id))
    }

    /// The full wizard's stored outcomes.
    var outcomes: [SetupStepID: SetupOutcome] {
        Dictionary(uniqueKeysWithValues: SetupStepID.fullOrder.compactMap { id in outcome(id).map { (id, $0) } })
    }

    /// This launch's store, made once: every wizard the app shows records into it.
    #if DEBUG
    static var current: SetupProgressStore {
        if let launched { return launched }
        let value = forLaunch(environment: VoiceMuxProcessEnvironment.current)
        launched = value
        return value
    }

    private static var launched: SetupProgressStore?

    /// Made again on the next read, for an in-process test's new launch.
    static func reloadForInProcessTests() { launched = nil }
    #else
    static let current = forLaunch(environment: VoiceMuxProcessEnvironment.current)
    #endif

    /// The store this launch uses. UI tests get their own suite, emptied at each launch and then given the outcomes
    /// `VOICEMUX_UI_TEST_SETUP_OUTCOMES` lists ("server=done,voice=skipped"), so no test inherits another's.
    static func forLaunch(environment: [String: String]) -> SetupProgressStore {
#if DEBUG || VOICEMUX_LIVE_UI_TESTING
        if environment["VOICEMUX_UI_TESTING"] == "1", let suite = UserDefaults(suiteName: uiTestingSuiteName) {
            suite.removePersistentDomain(forName: uiTestingSuiteName)
            let store = SetupProgressStore(defaults: suite)
            for pair in (environment["VOICEMUX_UI_TEST_SETUP_OUTCOMES"] ?? "").split(separator: ",") {
                let parts = pair.split(separator: "=").map(String.init)
                guard parts.count == 2, let id = SetupStepID(rawValue: parts[0]),
                      let outcome = SetupOutcome(rawValue: parts[1]) else { continue }
                store.record(outcome, for: id)
            }
            return store
        }
#endif
        return SetupProgressStore(defaults: .standard)
    }

    private static func outcomeKey(_ id: SetupStepID) -> String {
        "setup.outcome.\(id.rawValue)"
    }
}
