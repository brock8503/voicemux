import XCTest
@testable import VoiceMux

/// Settings' Shell History limit reaches every open session's history cache, whose menu header reads it.
/// Replaces the retired UI test ShellHistoryUITests.testTheSettingsStepperSetsHowManyCommandsTheMenuLists.
@MainActor
final class RootModelShellHistoryLimitTests: XCTestCase {
    func testAChangedLimitReachesEveryOpenSessionsCache() {
        let harness = makeRootModelHarness()
        func cache() -> ShellHistoryCache {
            ShellHistoryCache(
                limit: harness.model.terminalSettings.shellHistoryLimit,
                paneCurrentCommand: { _ in "zsh" },
                read: { shell, _ in ShellHistory(shell: shell, entries: []) }
            )
        }
        let first = cache()
        let second = cache()
        harness.model.shellHistoryCaches = [UUID(): first, UUID(): second]
        XCTAssertEqual(first.historyLimit, ShellHistory.defaultLimit)

        var settings = harness.model.terminalSettings
        settings.shellHistoryLimit = 40
        harness.model.setTerminalSettings(settings)

        XCTAssertEqual(first.historyLimit, 40)
        XCTAssertEqual(second.historyLimit, 40)
    }
}
