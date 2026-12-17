import Combine
import Foundation
import SwiftUI

// The agent: its configuration, secret, control, approvals and the SDK widget.
extension VoiceMuxRootModel {
    /// The UI-test settings (`VOICEMUX_UI_TEST_AGENT_*`) the agent's router, policy and highlights read, from the
    /// dependencies; none in Release.
    var agentTestEnvironment: [String: String] {
#if DEBUG || VOICEMUX_LIVE_UI_TESTING
        dependencies.agentTestEnvironment
#else
        [:]
#endif
    }

    /// The end of `init`: the agent's check-ins, set-up check, live-phase context, tool handler and host name, and
    /// the lazy coordinators, made in this order as their own subscriptions start when they are.
    func wireAgentSession() {
        configureAgentCheckIn()
        agentAudio.isAgentSetUp = { [weak self] in
            !(self?.agentConfiguration?.agentID.isEmpty ?? true)
        }
        // What changed while the conversation was connecting is told once it is live. The publisher
        // announces the phase before it lands, so the update is sent without checking it again.
        agentPhaseObservation = agent.$phase
            .removeDuplicates()
            .sink { [weak self] phase in
                if phase == .live { self?.tellAgentContext() }
            }
        let router = self.router
        agent.toolHandler = { await router.handle($0) }
        agent.hostServerName = { [weak self] in self?.agentConfiguration?.hostServerName }
        _ = approvalCoordinator
        _ = approvalCards
        _ = agentHighlights
        _ = agentAnnouncer
    }

    /// Shows where an action the agent runs out of sight acts, for the chip that names it
    /// (`AgentOffscreenActivity.show`).
    func showAgentActivity(_ activity: AgentOffscreenActivity) async {
        await AgentOffscreenActivity.show(activity, control: router.control)
    }

    /// The default policy, typing freely as Settings says. UI tests can let the agent type freely with
    /// `VOICEMUX_UI_TEST_AGENT_TYPE_FREELY=1` too, so act tools run without an approval UI.
    func agentApprovalPolicy() -> AgentApprovalPolicy {
        var policy = AgentApprovalPolicy()
        policy.typeFreely = terminalSettings.agentTypesFreely
#if DEBUG || VOICEMUX_LIVE_UI_TESTING
        if agentTestEnvironment["VOICEMUX_UI_TEST_AGENT_TYPE_FREELY"] == "1" {
            policy.typeFreely = true
        }
#endif
        return policy
    }

    func makeAgentControl() -> any VoiceMuxAppControlling {
        let live = VoiceMuxAppControl(model: self)
#if DEBUG || VOICEMUX_LIVE_UI_TESTING
        if agentTestEnvironment["VOICEMUX_UI_TEST_AGENT_CONTROL"] == "recording" {
            return RecordingVoiceMuxAppControl(wrapping: live, environment: agentTestEnvironment)
        }
#endif
        return live
    }

    /// Reads the agent's configuration again, after Settings saved it, and on the drawer's Try Again. A failed
    /// read keeps a configuration read before, and is logged once until a read works again.
    func reloadAgentConfiguration() async {
        do {
            let configuration = try await dependencies.agentCredentialStore.loadConfiguration()
            setAgentConfiguration(configuration)
            if agentConfigurationReadFailed {
                VoiceMuxLog.info(.agent, "configuration.loadRecovered")
                setAgentConfigurationReadFailed(false)
            }
        } catch {
            if !agentConfigurationReadFailed { VoiceMuxLog.error(.agent, "configuration.loadFailed", error: error) }
            setAgentConfigurationReadFailed(true)
        }
    }

    /// Called before `currentAppLifecyclePhase` takes `phase`.
    func rereadAgentConfigurationIfComingToTheFront(_ phase: GhosttyAppLifecyclePhase) {
        guard phase == .active, currentAppLifecyclePhase != .active, agentConfigurationUnreadable else { return }
        Task { await reloadAgentConfigurationIfUnreadable() }
    }

    /// A quiet second try while the configuration is unreadable: on coming to the front, and when the drawer or
    /// Agent Settings opens, when the phone is most likely unlocked.
    func reloadAgentConfigurationIfUnreadable() async {
        guard agentConfigurationUnreadable else { return }
        await reloadAgentConfiguration()
    }

    /// Saves the agent's settings from Settings, then reads them back so the next conversation uses them.
    /// `.keep` re-saves the stored secret as it is; a failed read of it fails the save rather than dropping it.
    func saveAgentConfiguration(_ configuration: AgentConfiguration, secret: AgentSecretEdit) async throws {
        let appSecret: String?
        switch secret {
        case .keep: appSecret = try await dependencies.agentCredentialStore.appSecret()
        case .set(let text): appSecret = text
        case .clear: appSecret = nil
        }
        try await dependencies.agentCredentialStore.save(configuration, appSecret: appSecret)
        await reloadAgentConfiguration()
    }

    /// Removes the stored app secret and nothing else: the stored configuration is saved back as it is,
    /// whatever Settings has half-edited.
    func removeAgentSecret() async throws {
        let stored = try await dependencies.agentCredentialStore.loadConfiguration()
            ?? AgentConfiguration(agentID: "", tokenEndpoint: nil, voiceEnabled: true)
        try await saveAgentConfiguration(stored, secret: .clear)
    }

#if DEBUG
    /// Whether the ElevenLabs SDK widget stands in for VoiceMux's own agent UI. Developer reference only.
    static let useSDKWidgetDefaultsKey = "agent.debug.useSDKWidget"

    /// The widget's session while it is on, `VoiceMuxToolRouter.noConversation` while it is off. A widget tool call
    /// is stamped with it on arrival and refused if the widget is turned off, or off and on again, before it runs.
    var agentWidgetSession: Int {
        usesSDKWidget ? widgetSessionCount : VoiceMuxToolRouter.noConversation
    }

    /// Routes the widget's tool calls through `router` under the widget's session.
    var agentWidgetToolBridge: AgentWidgetToolBridge {
        AgentWidgetToolBridge(router: router, conversation: { [weak self] in
            self?.agentWidgetSession ?? VoiceMuxToolRouter.noConversation
        })
    }

    struct AgentWidgetActiveError: LocalizedError {
        var errorDescription: String? { "The SDK widget is on. Turn it off in Settings to use the VoiceMux agent." }
    }

    /// The stored app secret, for the widget's token requests.
    func agentAppSecretForWidget() async -> String? {
        let secret = try? await dependencies.agentCredentialStore.appSecret()
        return (secret ?? "").isEmpty ? nil : secret
    }
#endif

    /// Whether an app secret is stored. Settings shows only that, never the secret.
    func hasStoredAgentSecret() async -> Bool {
        let secret = try? await dependencies.agentCredentialStore.appSecret()
        return !(secret ?? "").isEmpty
    }

    func makeAgentTransport() throws -> any AgentTransport {
        guard let agentConfiguration, !agentConfiguration.agentID.isEmpty else {
            throw AgentConfigurationError.missingAgent
        }
        #if DEBUG
        // No path may start a VoiceMux conversation while the SDK widget stands in for it.
        guard !usesSDKWidget else { throw AgentWidgetActiveError() }
        #endif
        // Beside the call, never before it: VoiceMux's tools and check-in opening on the agent, if they differ.
        ElevenLabsAgentUpkeep.shared.callStarting(agentID: agentConfiguration.agentID)
        return dependencies.agentTransportFactory(agentConfiguration)
    }

    /// The open sessions for Export Logs, one line each: the server's name and host, the session, its state.
    /// The open sessions for Export Logs: each by its server's id, never the server's name, user or host.
    func logExportSessionLines() -> [String] {
        activeSessions.map { session in
            "server \(session.target.server.id.uuidString): \(session.target.workspace.sessionName), "
                + session.runtimeState.traceLabel
        }
    }

    /// The conversation's start hands it the context as dynamic variables; later updates are told from there.
    func agentDynamicVariablesForStart() -> [String: String] {
        agentContextTold = agentContext
        var variables = AgentContextBuilder.dynamicVariables(from: agentContext)
        variables[ElevenLabsCheckInOpening.variable] = agentOpeningVariable()
        return variables
    }

    /// The saved shortcuts, for the agent's run_shortcut.
    func loadShortcuts() async throws -> [Shortcut] {
        try await dependencies.shortcutRepository.loadSnapshot().shortcuts
    }
}
