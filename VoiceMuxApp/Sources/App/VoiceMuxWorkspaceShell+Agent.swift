import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension VoiceMuxWorkspaceShell {
    var isAgentSetUp: Bool {
        !(model.agentConfiguration?.agentID.isEmpty ?? true)
    }

    /// The drawer's set-up hint: docks the agent, then opens Settings at the agent's section once the drawer's
    /// sheet has gone, since one sheet can't come up while another is still leaving.
    func openAgentSettings() {
        VoiceMuxLog.info(.agent, "setup.open")
        model.agent.presentation = .docked
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            terminalSettingsOpensAtAgent = true
            isTerminalSettingsPresented = true
        }
    }

    var setupContext: SetupContext {
        SetupContext(model: model, shortcutStore: shortcutStore, environment: VoiceMuxProcessEnvironment.current)
    }

    /// Once per launch, with the library loaded: the first-run wizard for someone new, or where a cut-short first
    /// run left off. Someone with servers, or who used the app before setup existed, isn't shown it.
    func presentFirstRunIfNeeded() {
        guard !Self.hasCheckedFirstRun else { return }
        Self.hasCheckedFirstRun = true
        let environment = VoiceMuxProcessEnvironment.current
        let progress = SetupProgressStore.current
        let hasPriorUse = SetupPriorUse.detect(
            storageRoot: (try? ApplicationStorage.voicemuxRoot()) ?? FileManager.default.temporaryDirectory,
            composerHistoryFile: ComposerHistoryStore.defaultDirectory.appendingPathComponent("history.json"),
            defaults: .standard
        )
        SetupPriorUse.markLaunched(defaults: .standard)
        let start = SetupLaunchPolicy.start(
            environment: environment, isFirstRunFinished: progress.isFirstRunFinished,
            isFirstRunStarted: progress.isFirstRunStarted, hasServers: !model.library.servers.isEmpty,
            hasPriorUse: hasPriorUse, outcomes: progress.outcomes
        )
        switch start {
        case .welcome:
            setupRun = SetupRun(
                kind: .firstLaunch,
                steps: SetupStepCatalog.fullSteps(context: setupContext),
                progress: progress
            )
        case .step(let id):
            setupRun = SetupRun(
                kind: .firstLaunch, steps: SetupStepCatalog.fullSteps(context: setupContext), progress: progress,
                startingAt: id
            )
        case .focused(let focus):
            setupRun = SetupStepCatalog.focusedRun(focus, context: setupContext)
        case nil:
            if !progress.isFirstRunFinished { progress.isFirstRunFinished = true }
        }
    }

    #if DEBUG
    var agentDeveloperActions: AgentDeveloperActions {
        AgentDeveloperActions(
            isEnabled: { model.usesSDKWidget },
            setEnabled: { await model.setUsesSDKWidget($0) }
        )
    }
    #else
    var agentDeveloperActions: Void { () }
    #endif

    var agentSettingsActions: AgentSettingsActions {
        AgentSettingsActions(
            configuration: { model.agentConfiguration },
            hasStoredSecret: { await model.hasStoredAgentSecret() },
            save: { configuration, secret in
                try await model.saveAgentConfiguration(configuration, secret: secret)
            },
            removeSecret: { try await model.removeAgentSecret() }
        )
    }

    var usesSDKWidget: Bool {
        #if DEBUG
        model.usesSDKWidget
        #else
        false
        #endif
    }
}
