import Foundation
import Observation
import UIKit

/// Step 2, Voice: from no ElevenLabs account to a working voice agent with VoiceMux's tools. The full wizard shows
/// it as one checklist page; the Voice group's focused wizard as three pages. Both save the Agent ID (and a private
/// agent's token endpoint and app secret) as Settings does. The ElevenLabs API key is used once, to sync the tools,
/// and kept nowhere: not in a store, not in a log, and not in memory once the sync ends, the app goes to the
/// background or the pages go away.
@Observable @MainActor final class VoiceSetupStep: SetupStep, SetupStepEnding {
    /// What the step reads and writes outside itself; tests and UI tests swap these.
    struct Dependencies {
        var configuration: @MainActor () -> AgentConfiguration?
        var save: @MainActor (AgentConfiguration, AgentSecretEdit) async throws -> Void
        var makeSync: @MainActor (_ fullControl: Bool) throws -> ElevenLabsToolSync
        var makeCall: @MainActor () -> VoiceSetupCall
        var pasteboard: @MainActor () -> any VoiceSetupPasteboard
        /// Whether the app runs the full-control tools; the sync sends the catalog that matches.
        var fullControl: Bool
    }

    enum SyncState: Equatable {
        case idle
        case planning
        /// Read, nothing written: the page shows the plan and Apply.
        case planned(ElevenLabsToolSync.Plan)
        case applying(ElevenLabsToolSync.Plan)
        case synced(ElevenLabsToolSync.Report)
        case failed(String)
    }

    let id = SetupStepID.voice
    let title = "Voice"
    let settingsRowTitle = "Set up voice…"
    var canSkip: Bool { true }

    /// The checklist has Skip voice under Continue; the focused pages have only the header's.
    func showsHeaderSkip(in mode: SetupMode) -> Bool { mode != .full }

    var agentIDText = ""
    var tokenEndpointText = ""
    /// Typed in this run; empty keeps the stored secret.
    var appSecretText = ""
    /// Private agent: the token endpoint and app secret count only while it is on.
    var showsPrivateAgent = false
    /// Used once by the sync. Never stored.
    var apiKey = ""
    private(set) var syncState = SyncState.idle
    private(set) var isSaving = false
    private(set) var saveError: String?
    /// The tools were synced in this run: row 4's check.
    private(set) var didSync = false

    @ObservationIgnored private let dependencies: Dependencies
    @ObservationIgnored private var clipboard = VoiceSetupClipboard()
    @ObservationIgnored private var madeCall: VoiceSetupCall?

    init(dependencies: Dependencies) {
        self.dependencies = dependencies
        if let stored = dependencies.configuration() {
            agentIDText = stored.agentID
            tokenEndpointText = stored.tokenEndpoint?.absoluteString ?? ""
            showsPrivateAgent = stored.tokenEndpoint != nil
        }
    }

    convenience init(context: SetupContext) {
        self.init(dependencies: .live(context))
    }

    // MARK: SetupStep

    var settingsBadge: String? {
        let stored = dependencies.configuration()?.agentID ?? ""
        return stored.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "not set up" : nil
    }

    func pageCount(in mode: SetupMode) -> Int { mode == .full ? 1 : 3 }

    func page(at index: Int, in mode: SetupMode, actions: SetupPageActions) -> SetupPage {
        VoiceSetupPages.page(step: self, index: index, mode: mode, actions: actions)
    }

    func doneSummary() -> String { "Voice with ElevenLabs" }

    // MARK: SetupStepEnding

    /// Skipped or done, the call ends and the key goes, as when the pages go.
    func stepConcluded(_ outcome: SetupOutcome) { pagesGone() }

    func wizardClosed() { pagesGone() }

    // MARK: The Agent ID

    /// The field's Agent ID, when it is one.
    var agentID: String? { VoiceSetupClipboard.agentID(in: agentIDText) }

    /// The token endpoint, none while Private agent is off.
    var endpoint: AgentEndpointInput {
        showsPrivateAgent ? AgentEndpointInput(text: tokenEndpointText) : .none
    }

    /// Continue and the test call need an ID, and an endpoint that is either absent or https.
    var canSave: Bool { agentID != nil && endpoint != .invalid }

    var fullControl: Bool { dependencies.fullControl }

    /// The app went to the background while a page showed. What was copied meanwhile is looked at on return; the
    /// key and a plan waiting for Apply are dropped.
    func appLeft() {
        clipboard.noteLeft(changeCount: dependencies.pasteboard().changeCount)
        forgetKey()
    }

    /// The app came back: an Agent ID copied while it was away fills an empty field.
    func appReturned() {
        let (outcome, found) = clipboard.takeAgentID(fieldIsEmpty: agentID == nil, from: dependencies.pasteboard())
        guard outcome != .notRead else { return }
        VoiceMuxLog.info(.settings, "setup.voice.clipboard", ["outcome": outcome.rawValue])
        if let found { agentIDText = found }
    }

    /// The pages went away: the call ends and the key goes.
    func pagesGone() {
        madeCall?.hangUp()
        forgetKey()
    }

    /// Saves the ID as Settings does, keeping what Settings alone sets (voice on or off, the host server's name).
    /// False, with `saveError` set, when it couldn't.
    @discardableResult
    func saveConfiguration() async -> Bool {
        guard let agentID, endpoint != .invalid else { return false }
        var configuration = dependencies.configuration()
            ?? AgentConfiguration(agentID: "", tokenEndpoint: nil, voiceEnabled: true)
        configuration.agentID = agentID
        configuration.tokenEndpoint = endpoint.url
        let secret: AgentSecretEdit = showsPrivateAgent && !appSecretText.isEmpty ? .set(appSecretText) : .keep
        isSaving = true
        saveError = nil
        defer { isSaving = false }
        do {
            try await dependencies.save(configuration, secret)
            appSecretText = ""
            VoiceMuxLog.info(.settings, "setup.voice.save", ["outcome": "saved"])
            return true
        } catch {
            saveError = "Couldn't save the agent: \(error.localizedDescription)"
            VoiceMuxLog.error(.settings, "setup.voice.save.failed", ["outcome": "failed"], error: error)
            return false
        }
    }

    // MARK: The tools

    var canPlanSync: Bool {
        agentID != nil && !apiKey.isEmpty && syncState != .planning && !isApplying
    }

    private var isApplying: Bool {
        if case .applying = syncState { return true }
        return false
    }

    /// Reads the agent and the workspace and shows what the sync would do. Writes nothing.
    func planSync() {
        guard canPlanSync, let agentID else { return }
        let key = apiKey
        syncState = .planning
        Task {
            do {
                let plan = try await dependencies.makeSync(fullControl).plan(agentID: agentID, apiKey: key)
                guard syncState == .planning else { return }
                syncState = .planned(plan)
                VoiceMuxLog.info(.settings, "setup.voice.sync", ["outcome": "planned", "inSync": plan.isInSync])
            } catch {
                fail(error)
            }
        }
    }

    /// Writes the plan on screen, then forgets the key.
    func applySync() {
        guard case .planned(let plan) = syncState, let agentID, !apiKey.isEmpty else { return }
        let key = apiKey
        syncState = .applying(plan)
        Task {
            do {
                let report = try await dependencies.makeSync(fullControl).apply(plan, agentID: agentID, apiKey: key)
                syncState = .synced(report)
                didSync = true
                apiKey = ""
                VoiceMuxLog.info(.settings, "setup.voice.sync", [
                    "outcome": "synced", "created": report.created, "updated": report.updated,
                    "attached": report.attached, "detached": report.detached,
                ])
            } catch {
                fail(error)
            }
        }
    }

    /// Puts the plan away unapplied. The key stays for another try.
    func cancelSync() {
        if case .planned = syncState { syncState = .idle }
    }

    private func fail(_ error: any Error) {
        apiKey = ""
        let failure = error as? ElevenLabsToolSync.Failure
        syncState = .failed(failure?.errorDescription ?? "The sync failed.")
        VoiceMuxLog.error(
            .settings, "setup.voice.sync.failed",
            ["outcome": "failed", "step": failure?.step?.rawValue ?? "none"],
            error: failure ?? error
        )
    }

    private func forgetKey() {
        apiKey = ""
        if case .planned = syncState { syncState = .idle }
        if case .planning = syncState { syncState = .idle }
    }

    // MARK: The test call

    var call: VoiceSetupCall {
        if let madeCall { return madeCall }
        let made = dependencies.makeCall()
        madeCall = made
        return made
    }

    /// Saves first: the conversation reads the stored configuration.
    func startCall() {
        guard canSave, !call.isOnCall else { return }
        Task {
            guard await saveConfiguration() else { return }
            call.start()
        }
    }

    // MARK: The checklist

    /// Rows 1 to 5: the account and the agent can't be seen from the app, so an Agent ID checks them; the tools
    /// and the call count only when done in this run.
    func isRowDone(_ row: Int) -> Bool {
        switch row {
        case 1, 2, 3: agentID != nil
        case 4: didSync
        case 5: madeCall?.heard ?? false
        default: false
        }
    }
}

extension VoiceSetupStep.Dependencies {
    /// The app's: the root model's configuration and agent session, the general pasteboard and ElevenLabs. Debug
    /// and live UI-testing builds swap in the fakes `VOICEMUX_UI_TEST_SETUP_VOICE_*` ask for.
    @MainActor static func live(_ context: SetupContext) -> Self {
        let model = context.model
        var dependencies = Self(
            configuration: { [weak model] in model?.agentConfiguration },
            save: { [weak model] configuration, secret in
                try await model?.saveAgentConfiguration(configuration, secret: secret)
            },
            makeSync: { fullControl in try ElevenLabsToolSync(fullControl: fullControl) },
            makeCall: { VoiceSetupCall(agent: model.agent) },
            pasteboard: { UIPasteboard.general },
            fullControl: AgentApprovalPolicy().fullControlEnabled
        )
#if DEBUG || VOICEMUX_LIVE_UI_TESTING
        VoiceSetupUITestFakes.apply(to: &dependencies, environment: context.environment)
#endif
        return dependencies
    }
}
