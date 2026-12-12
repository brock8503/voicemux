import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension TerminalSettingsView {
    var detailedLoggingBinding: Binding<Bool> {
        Binding(
            get: { detailedLoggingUntil.map { Date() < $0 } ?? false },
            set: { on in
                VoiceMuxLogSettings.shared.setDetailed(on)
                detailedLoggingUntil = VoiceMuxLogSettings.shared.detailedUntil
                VoiceMuxLog.info(.settings, "detailedLogging.changed", ["on": on])
            }
        )
    }

    var microphoneEarlyBinding: Binding<Bool> {
        Binding(
            get: { preparesMicrophoneEarly },
            set: { isOn in GhosttyMicrophoneEarly.set(isOn, in: .standard) }
        )
    }

    var keyboardBackdropBinding: Binding<Bool> {
        Binding(
            get: { isKeyboardBackdropSolid },
            set: { on in GhosttyKeyboardBackdropExperiment.set(on, in: .standard) }
        )
    }

    var detailedLoggingDetail: String {
        guard let until = detailedLoggingUntil, Date() < until else {
            return "Records more to help find a problem, for 24 hours. Never terminal text, typing or speech."
        }
        return "On until \(until.formatted(date: .omitted, time: .shortened)). Never terminal text, typing or speech."
    }

    /// Builds the export (`VoiceMuxLogExport`) and offers it in the share sheet.
    func exportLogs() {
        do {
            let export = try VoiceMuxLogExport.make(sessions: logExportSessions())
            lastExportSummary = export.summary
            exportedLogs = ExportedLogs(url: export.url)
            VoiceMuxLog.info(.settings, "logs.exported", ["zip": export.url.pathExtension == "zip"])
        } catch {
            VoiceMuxLog.error(.settings, "logs.exportFailed", error: error)
            VoiceMuxToastQueue.shared.post(
                .error, "Couldn’t export the logs", action: .init(title: ErrorCopy.tryAgain) { exportLogs() }
            )
        }
    }

    static func shown(_ settings: TerminalSettings) -> TerminalSettings {
        var shown = settings
        shown.overriddenKeys = []
        return shown
    }

    /// Sets `key` and makes it this iPhone's override. Where the server's tmux config sets `key`, the value is
    /// pinned even when it is the server's own, so it stays when the server's changes.
    func set(_ key: TerminalSettingKey, _ mutation: @escaping (inout TerminalSettings) -> Void) {
        mutation(&settings)
        let serverID = tmuxServer?.id
        let pins = model.tmuxValueDescription(of: key, serverID: serverID) != nil
        Task {
            if pins {
                await model.pinTerminalSetting(key, serverID: serverID, mutation)
            } else {
                await model.setTerminalSettingOverride(serverID: serverID, mutation)
            }
        }
    }

    /// Edits a setting only this iPhone has, which no server's tmux config sets.
    private func setDeviceOnly(_ mutation: @escaping (inout TerminalSettings) -> Void) {
        mutation(&settings)
        Task { await model.updateTerminalSettings(mutation) }
    }

    var typefaceBinding: Binding<TerminalFontChoice?> {
        Binding(
            get: { settings.font },
            set: { value in set(.font) { $0.font = value } }
        )
    }

    func handleFontImport(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let hasScopedAccess = url.startAccessingSecurityScopedResource()
            defer {
                if hasScopedAccess {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            let font = try CustomFontStore.shared.importFont(from: url)
            fontImportFailed = false
            settings.importedFonts.removeAll { $0.fileName == font.fileName }
            settings.importedFonts.append(font)
            settings.font = font
            // The font joins this iPhone's list before it is chosen, and choosing it is this iPhone's choice.
            Task {
                await model.updateTerminalSettings { settings in
                    settings.importedFonts.removeAll { $0.fileName == font.fileName }
                    settings.importedFonts.append(font)
                }
                await model.pinTerminalSetting(.font, serverID: tmuxServer?.id) { $0.font = font }
            }
        } catch {
            fontImportFailed = true
        }
    }

    /// Unregisters and deletes `font`, falling back to JetBrains Mono when it was the typeface.
    func removeImportedFont(_ font: TerminalFontChoice) {
        do {
            try CustomFontStore.shared.remove(font)
        } catch {
            VoiceMuxLog.warning(.settings, "font.removeFailed", error: error)
        }
        setDeviceOnly { settings in
            if settings.font == font { settings.font = nil }
            settings.importedFonts.removeAll { $0 == font }
        }
    }

    var useDefaultFontBinding: Binding<Bool> {
        Binding(
            get: { settings.fontSize == nil },
            set: { useDefault in
                set(.fontSize) { $0.fontSize = useDefault ? nil : TerminalSettings.defaultExplicitFontSize }
            }
        )
    }

    /// Off, the terminal's pinched size goes (`TerminalSettings.pinchedFontSize`) and it draws at Font size again.
    var pinchResizesTextBinding: Binding<Bool> {
        Binding(
            get: { settings.pinchResizesText },
            set: { isOn in
                setDeviceOnly { settings in
                    settings.pinchResizesText = isOn
                    if !isOn { settings.pinchedFontSize = nil }
                }
            }
        )
    }

    var explicitFontSizeBinding: Binding<Double> {
        Binding(
            get: { Double(settings.fontSize ?? TerminalSettings.defaultExplicitFontSize) },
            set: { value in set(.fontSize) { $0.fontSize = Float32(value) } }
        )
    }

    var themeBinding: Binding<TerminalTheme> {
        Binding(
            get: { settings.theme },
            set: { value in set(.theme) { $0.theme = value } }
        )
    }

    var allowInsecureRSAHostKeysBinding: Binding<Bool> {
        Binding(
            get: { settings.allowInsecureRSAHostKeys },
            set: { value in setDeviceOnly { $0.allowInsecureRSAHostKeys = value } }
        )
    }

    var zoomMultipaneWindowsByDefaultBinding: Binding<Bool> {
        Binding(
            get: { settings.zoomMultipaneWindowsByDefault },
            set: { value in set(.zoomMultipane) { $0.zoomMultipaneWindowsByDefault = value } }
        )
    }

    var keepsScreenOnBinding: Binding<Bool> {
        Binding(
            get: { settings.keepsScreenOn },
            set: { value in setDeviceOnly { $0.keepsScreenOn = value } }
        )
    }

    var usesTallTerminalBinding: Binding<Bool> {
        Binding(
            get: { settings.usesTallTerminal },
            set: { value in setDeviceOnly { $0.usesTallTerminal = value } }
        )
    }

    var terminalWidthPercentBinding: Binding<Int> {
        Binding(
            get: { settings.terminalWidthPercent },
            set: { percent in
                guard percent != settings.terminalWidthPercent else { return }
                setDeviceOnly { $0.terminalWidthPercent = percent }
            }
        )
    }

    var shellHistoryLimitBinding: Binding<Int> {
        Binding(
            get: { settings.shellHistoryLimit },
            set: { value in setDeviceOnly { $0.shellHistoryLimit = value } }
        )
    }

    #if DEBUG
    var tallScreenFactorBinding: Binding<Double> {
        Binding(
            get: { settings.tallScreenFactor },
            set: { value in
                guard value != settings.tallScreenFactor else { return }
                setDeviceOnly { $0.tallScreenFactor = value }
            }
        )
    }
    #endif

    var predictsTypingBinding: Binding<Bool> {
        Binding(
            get: { settings.predictsTyping },
            set: { value in set(.predictsTyping) { $0.predictsTyping = value } }
        )
    }

    var vibratesForBellsAndAgentsBinding: Binding<Bool> {
        Binding(
            get: { settings.vibratesForBellsAndAgents },
            set: { value in set(.hapticsBells) { $0.vibratesForBellsAndAgents = value } }
        )
    }

    var agentTypesFreelyBinding: Binding<Bool> {
        Binding(
            get: { settings.agentTypesFreely },
            set: { value in setDeviceOnly { $0.agentTypesFreely = value } }
        )
    }

    var vibratesForKeysAndButtonsBinding: Binding<Bool> {
        Binding(
            get: { settings.vibratesForKeysAndButtons },
            set: { value in set(.hapticsKeys) { $0.vibratesForKeysAndButtons = value } }
        )
    }

    /// Whether the inspected server sets its own toolbar, which this iPhone's toolbar keys then don't apply to.
    var tmuxSetsToolbar: Bool {
        tmuxServer.flatMap { model.tmuxConfigs[$0.id] }?.definesAny(.toolbar) == true
    }

    /// The toolbar's and composer row's lists, which only this iPhone has: an edit saves just those.
    var inputSurfaceSettingsBinding: Binding<TerminalSettings> {
        Binding(
            get: { settings },
            set: { value in
                setDeviceOnly {
                    $0.toolbarKeys = value.toolbarKeys
                    $0.toolbarAdditions = value.toolbarAdditions
                    $0.composerAdditions = value.composerAdditions
                    $0.composerBase = value.composerBase
                }
            }
        )
    }
}
