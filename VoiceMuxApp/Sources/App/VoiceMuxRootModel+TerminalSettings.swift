import Combine
import Foundation
import SwiftUI

// Terminal settings: the device's, each server's overrides and pins, and tmux's.
extension VoiceMuxRootModel {
    /// Edits this device's settings. A setting a server's tmux options can set that the edit changes becomes this
    /// device's override, or the server's value would go on winning over the user's choice.
    func updateTerminalSettings(_ mutation: (inout TerminalSettings) -> Void) async {
        var updated = terminalSettings
        mutation(&updated)
        updated.overriddenKeys.formUnion(updated.differingKeys(from: terminalSettings))
        await saveDeviceTerminalSettings(updated)
    }

    /// Edits the settings on screen and pins what the edit changed on this device, so it wins on every server.
    func setTerminalSettingOverride(_ mutation: (inout TerminalSettings) -> Void) async {
        await setTerminalSettingOverride(serverID: settingsServerID, mutation)
    }

    /// Edits the settings of `serverID`'s sessions, as Settings shows them, and pins what the edit changed on this
    /// device, so it wins on every server.
    func setTerminalSettingOverride(serverID: UUID?, _ mutation: (inout TerminalSettings) -> Void) async {
        let before = effectiveTerminalSettings(serverID: serverID)
        var after = before
        mutation(&after)
        let changed = after.differingKeys(from: before)
        guard !changed.isEmpty else { return }
        var updated = terminalSettings
        for key in changed {
            updated.setValue(of: key, from: after)
        }
        updated.overriddenKeys.formUnion(changed)
        await saveDeviceTerminalSettings(updated)
    }

    /// Sets `key` on screen and pins it on this device even when the value is the one already in effect: picking
    /// the server's own value keeps it when the server's tmux config changes.
    func pinTerminalSetting(_ key: TerminalSettingKey, _ mutation: (inout TerminalSettings) -> Void) async {
        await pinTerminalSetting(key, serverID: settingsServerID, mutation)
    }

    /// Sets `key` as it is on `serverID`'s sessions and pins it on this device, as `pinTerminalSetting(_:_:)`.
    func pinTerminalSetting(
        _ key: TerminalSettingKey,
        serverID: UUID?,
        _ mutation: (inout TerminalSettings) -> Void
    ) async {
        var after = effectiveTerminalSettings(serverID: serverID)
        mutation(&after)
        var updated = terminalSettings
        updated.setValue(of: key, from: after)
        updated.overriddenKeys.insert(key)
        guard updated != terminalSettings else { return }
        await saveDeviceTerminalSettings(updated)
    }

    /// Lets `key` follow each server's tmux options again, then the built-in default.
    func clearTerminalSettingOverride(_ key: TerminalSettingKey) async {
        guard terminalSettings.overriddenKeys.contains(key) else { return }
        var updated = terminalSettings
        updated.overriddenKeys.remove(key)
        await saveDeviceTerminalSettings(updated)
    }

    /// The settings a session on `serverID` uses: this device's overrides, else the server's tmux options, else
    /// the built-in defaults. Nil, as in the library, has no tmux layer.
    func effectiveTerminalSettings(serverID: UUID?) -> TerminalSettings {
        resolvedTerminalSettings(serverID: serverID).settings
    }

    /// The settings the library shows and warms the renderer with: this device's overrides, else the defaults.
    var libraryTerminalSettings: TerminalSettings {
        effectiveTerminalSettings(serverID: nil)
    }

    /// The server of the session on screen; nil in the library.
    var settingsServerID: UUID? {
        guard case .terminal(let id) = state else { return nil }
        return VoiceMuxActiveSessionCollection.session(id, in: activeSessions)?.target.server.id
    }

    /// The settings of what is on screen: the shown session's, or the library's.
    var onScreenTerminalSettings: TerminalSettings {
        effectiveTerminalSettings(serverID: settingsServerID)
    }

    /// The server of the session last on screen, which stays after going back to the library; nil once that
    /// server is deleted or stops using its tmux config.
    var lastShownServerID: UUID? {
        guard let id = lastShownServerRecord, library.server(id: id)?.usesTmuxConfig == true else { return nil }
        return id
    }

    /// The servers whose tmux config Settings can show, in library order: each that uses its config and whose
    /// config, live or cached, sets something for VoiceMux.
    var tmuxInspectableServers: [SavedServer] {
        library.servers.filter { $0.usesTmuxConfig && tmuxConfigs[$0.id]?.hasOptions == true }
    }

    /// The server whose tmux config Settings shows when it opens: the session on screen's, else the one last
    /// shown, else the first it can show; nil when it can show none.
    var defaultTmuxInspectedServerID: UUID? {
        let inspectable = tmuxInspectableServers.map(\.id)
        let preferred = [settingsServerID, lastShownServerID].compactMap { $0 }
        return preferred.first(where: inspectable.contains) ?? inspectable.first
    }

    func rememberShownServer() {
        guard let id = settingsServerID, id != lastShownServerRecord else { return }
        lastShownServerRecord = id
    }

    /// What is wrong with the server's tmux options: the ones refused when they were read, and the ones this
    /// device can't follow (a font that isn't on it).
    func tmuxConfigProblems(serverID: UUID) -> [TmuxConfigProblem] {
        guard let config = tmuxConfigs[serverID] else { return [] }
        return config.problems + resolvedTerminalSettings(serverID: serverID).problems
    }

    /// Where the value of `key` on `serverID`'s sessions comes from. A tmux font this iPhone doesn't have isn't the
    /// one in use, so it counts as the default.
    func terminalSettingSource(of key: TerminalSettingKey, serverID: UUID?) -> TerminalSettingSource {
        let source = TerminalSettingsResolver.source(
            of: key,
            device: terminalSettings,
            tmux: serverID.flatMap { tmuxConfigs[$0] }?.scalars
        )
        if source == .tmux, key == .font,
           resolvedTerminalSettings(serverID: serverID).problems.contains(where: { $0.option == "@voicemux-font" }) {
            return .builtIn
        }
        return source
    }

    /// The value `serverID`'s tmux config sets for `key`, in words, or nil when it sets none.
    func tmuxValueDescription(of key: TerminalSettingKey, serverID: UUID?) -> String? {
        TerminalSettingsResolver.tmuxValueDescription(of: key, tmux: serverID.flatMap { tmuxConfigs[$0] }?.scalars)
    }

    /// Whether the value `serverID`'s tmux config sets for `key` can't be used here: a font this iPhone doesn't
    /// have. Settings doesn't offer it back, as following it would show the default.
    func tmuxValueIsMissing(of key: TerminalSettingKey, serverID: UUID?) -> Bool {
        guard key == .font, let family = serverID.flatMap({ tmuxConfigs[$0] })?.scalars.fontFamily else { return false }
        return TerminalSettingsResolver.isMissing(family, importedFonts: terminalSettings.importedFonts)
    }

    private func resolvedTerminalSettings(
        serverID: UUID?
    ) -> (settings: TerminalSettings, problems: [TmuxConfigProblem]) {
        TerminalSettingsResolver.resolve(
            device: terminalSettings,
            tmux: serverID.flatMap { tmuxConfigs[$0] }?.scalars,
            builtIn: .builtInDefault(zoomMultipane: dependencies.defaultZoomMultipaneWindows)
        )
    }

    /// Haptics and the app's typeface follow the settings on screen.
    func followOnScreenTerminalSettings() {
        let settings = onScreenTerminalSettings
        Haptic.follow(settings)
        VoiceMuxFont.setChoice(settings.font)
    }

    private func saveDeviceTerminalSettings(_ proposed: TerminalSettings) async {
        var updated = proposed
        // Settings' Font size, set or given back to the default or the server, wins over a pinch's size.
        if updated.fontSize != terminalSettings.fontSize
            || updated.overriddenKeys.contains(.fontSize) != terminalSettings.overriddenKeys.contains(.fontSize) {
            updated.pinchedFontSize = nil
        }
        if !updated.pinchResizesText { updated.pinchedFontSize = nil }
        do {
            try await dependencies.settingsRepository.saveSettings(updated)
        } catch {
            VoiceMuxLog.error(.settings, "terminalSettings.saveFailed", error: error)
            unsavedTerminalSettings = proposed
            setTerminalSettingsSaveFailed(true)
            return
        }

        unsavedTerminalSettings = nil
        setTerminalSettingsSaveFailed(false)
        setTerminalSettings(updated)
        dependencies.applyHostKeyPolicy(allowInsecureRSA: updated.allowInsecureRSAHostKeys)
        applyTerminalSettingsToActiveSessions()
    }

    func dismissTerminalSettingsSaveFailure() {
        setTerminalSettingsSaveFailed(false)
    }

    /// Saves the settings the last save failed on, as they were.
    func retryTerminalSettingsSave() async {
        guard let unsaved = unsavedTerminalSettings else { return }
        await saveDeviceTerminalSettings(unsaved)
    }
}
