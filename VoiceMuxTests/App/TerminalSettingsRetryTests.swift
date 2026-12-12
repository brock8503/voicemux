import XCTest
@testable import VoiceMux

/// Settings that couldn't be saved are kept aside, so the toast's Try Again saves them as they were.
@MainActor
final class TerminalSettingsRetryTests: XCTestCase {
    private actor FailsOnceRepository: TerminalSettingsRepository {
        private var settings = TerminalSettings.default
        private var fails = true
        private(set) var saved: [TerminalSettings] = []

        func loadSettings() async throws -> TerminalSettings { settings }

        func saveSettings(_ settings: TerminalSettings) async throws {
            if fails {
                fails = false
                throw CocoaError(.fileWriteUnknown)
            }
            saved.append(settings)
            self.settings = settings
        }
    }

    func testTryAgainSavesTheSettingsThatFailed() async {
        let repository = FailsOnceRepository()
        let harness = makeRootModelHarness(servers: [], workspaces: [], settingsRepository: repository)
        await harness.model.load()

        await harness.model.updateTerminalSettings { $0.fontSize = 19 }
        XCTAssertTrue(harness.model.terminalSettingsSaveFailed)
        XCTAssertNotEqual(harness.model.terminalSettings.fontSize, 19)
        harness.model.dismissTerminalSettingsSaveFailure()

        await harness.model.retryTerminalSettingsSave()
        XCTAssertFalse(harness.model.terminalSettingsSaveFailed)
        XCTAssertEqual(harness.model.terminalSettings.fontSize, 19)
        let saved = await repository.saved
        XCTAssertEqual(saved.map(\.fontSize), [19])
    }

    func testTryAgainWithNothingUnsavedDoesNothing() async {
        let repository = FailsOnceRepository()
        let harness = makeRootModelHarness(servers: [], workspaces: [], settingsRepository: repository)
        await harness.model.load()
        await harness.model.retryTerminalSettingsSave()
        let saved = await repository.saved
        XCTAssertTrue(saved.isEmpty)
    }
}
