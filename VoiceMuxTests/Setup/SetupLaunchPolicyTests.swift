@testable import VoiceMux
import XCTest

@MainActor
final class SetupLaunchPolicyTests: XCTestCase {
    private func start(
        environment: [String: String] = [:],
        finished: Bool = false,
        started: Bool = false,
        hasServers: Bool = false,
        hasPriorUse: Bool = false,
        outcomes: [SetupStepID: SetupOutcome] = [:]
    ) -> SetupLaunchPolicy.Start? {
        SetupLaunchPolicy.start(
            environment: environment, isFirstRunFinished: finished, isFirstRunStarted: started, hasServers: hasServers,
            hasPriorUse: hasPriorUse, outcomes: outcomes
        )
    }

    func testAFreshInstallStartsAtWelcome() {
        XCTAssertEqual(start(), .welcome)
    }

    func testAnExistingUserWithServersNeverSeesTheFirstRun() {
        XCTAssertNil(start(hasServers: true))
    }

    func testSomeoneWhoUsedTheAppBeforeIsNotAmbushed() {
        XCTAssertNil(start(hasPriorUse: true))
    }

    func testResumesAtTheFirstStepWithoutAnOutcome() {
        XCTAssertEqual(start(hasPriorUse: true, outcomes: [.server: .done, .voice: .skipped]), .step(.tour))
    }

    /// Killed on Welcome, or in step 1 after it saved a server: launching again carries on with the first run, whatever
    /// this launch's own marker or the new server says.
    func testAFirstRunCutShortBeforeAnyOutcomeResumes() {
        XCTAssertEqual(start(started: true, hasPriorUse: true), .welcome)
        XCTAssertEqual(start(started: true, hasServers: true, hasPriorUse: true), .welcome)
        XCTAssertEqual(start(started: true, hasServers: true, outcomes: [.server: .done]), .step(.voice))
    }

    func testAFirstRunWithEveryOutcomeShowsNothing() {
        let all = Dictionary(uniqueKeysWithValues: SetupStepID.fullOrder.map { ($0, SetupOutcome.done) })
        XCTAssertNil(start(outcomes: all))
    }

    func testAFinishedFirstRunShowsNothing() {
        XCTAssertNil(start(finished: true))
        XCTAssertNil(start(finished: true, outcomes: [.server: .done]))
    }

    func testUITestingShowsNothingUnlessAsked() {
        XCTAssertNil(start(environment: ["VOICEMUX_UI_TESTING": "1"]))
    }

    func testUITestingCanAskForEachStart() {
        let testing = ["VOICEMUX_UI_TESTING": "1"]
        XCTAssertEqual(start(environment: testing.merging(["VOICEMUX_UI_TEST_SETUP": "firstLaunch"]) { $1 }), .welcome)
        XCTAssertEqual(
            start(environment: testing.merging(["VOICEMUX_UI_TEST_SETUP_START": "voice"]) { $1 }), .step(.voice)
        )
        XCTAssertEqual(
            start(environment: testing.merging(["VOICEMUX_UI_TEST_SETUP_FOCUSED": "tmux"]) { $1 }), .focused(.tmux)
        )
        // Asked for, it shows even where a person's install wouldn't.
        XCTAssertEqual(
            start(
                environment: testing.merging(["VOICEMUX_UI_TEST_SETUP": "firstLaunch"]) { $1 },
                finished: true, hasServers: true
            ),
            .welcome
        )
    }

    func testProgressStoreSeedsOutcomesForUITests() {
        let seeded = SetupProgressStore.forLaunch(environment: [
            "VOICEMUX_UI_TESTING": "1", "VOICEMUX_UI_TEST_SETUP_OUTCOMES": "server=done,voice=skipped",
        ])
        XCTAssertEqual(seeded.outcome(.server), .done)
        XCTAssertEqual(seeded.outcome(.voice), .skipped)
        XCTAssertNil(seeded.outcome(.tour))
        seeded.isFirstRunFinished = true

        let fresh = SetupProgressStore.forLaunch(environment: ["VOICEMUX_UI_TESTING": "1"])
        XCTAssertNil(fresh.outcome(.server))
        XCTAssertFalse(fresh.isFirstRunFinished)
    }

    func testPriorUseIsAnyFileAnEarlierBuildWroteOnUse() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent("SetupPriorUse-\(UUID().uuidString)")
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }
        let history = root.appendingPathComponent("ComposerHistory/history.json")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "SetupPriorUseTests"))
        defaults.removePersistentDomain(forName: "SetupPriorUseTests")

        func detect() -> Bool {
            SetupPriorUse.detect(storageRoot: root, composerHistoryFile: history, defaults: defaults)
        }

        XCTAssertFalse(detect())
        for name in ["terminal-settings.json", "servers.json", "ssh-identities.json", "trusted-hosts.json"] {
            let file = root.appendingPathComponent(name)
            try Data("{}".utf8).write(to: file)
            XCTAssertTrue(detect(), name)
            try fileManager.removeItem(at: file)
        }
        XCTAssertFalse(detect())

        // Every launch writes the starter shortcuts, a fresh install's first too.
        try Data("{}".utf8).write(to: root.appendingPathComponent("shortcuts.json"))
        XCTAssertFalse(detect(), "shortcuts.json counted as use")

        try fileManager.createDirectory(at: history.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: history)
        XCTAssertTrue(detect())
        try fileManager.removeItem(at: history)

        SetupPriorUse.markLaunched(defaults: defaults)
        XCTAssertTrue(detect())
    }
}
