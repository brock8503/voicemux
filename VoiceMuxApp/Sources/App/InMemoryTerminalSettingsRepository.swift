#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

/// UI tests' settings, kept in memory.
actor InMemoryTerminalSettingsRepository: TerminalSettingsRepository {
    private var settings: TerminalSettings

    init(settings: TerminalSettings = .default) {
        self.settings = settings
    }

    func loadSettings() async throws -> TerminalSettings {
        settings
    }

    /// `VOICEMUX_UI_TEST_SETTINGS_SAVE_FAILS=once` fails the first save, so Try Again then saves.
    private var failsNextSave = VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_SETTINGS_SAVE_FAILS"] == "once"

    func saveSettings(_ settings: TerminalSettings) async throws {
        if failsNextSave {
            failsNextSave = false
            throw CocoaError(.fileWriteUnknown)
        }
        self.settings = settings
    }
}
#endif
