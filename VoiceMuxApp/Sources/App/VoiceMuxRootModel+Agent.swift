import Combine
import Foundation
import SwiftUI

// The agent: its configuration, secret, control, approvals and the SDK widget.
extension VoiceMuxRootModel {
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

    /// Reads the agent's configuration again, after Settings saved it.
    func reloadAgentConfiguration() async {
        do {
            agentConfiguration = try await dependencies.agentCredentialStore.loadConfiguration()
        } catch {
            VoiceMuxLog.error(.agent, "configuration.loadFailed", error: error)
            agentConfiguration = nil
        }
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

    /// Turning the widget on ends a live VoiceMux conversation, so two microphones are never open. The flag is
    /// set first: a VoiceMux launch that comes in while the conversation ends is then refused.
    func setUsesSDKWidget(_ enabled: Bool) async {
        guard enabled != usesSDKWidget else { return }
        UserDefaults.standard.set(enabled, forKey: Self.useSDKWidgetDefaultsKey)
        usesSDKWidget = enabled
        if enabled {
            widgetSessionCount += 1
            await agent.end(reason: "Switched to the SDK widget.")
        }
    }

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
        return AgentContextBuilder.dynamicVariables(from: agentContext)
    }

    /// The saved shortcuts, for the agent's run_shortcut.
    func loadShortcuts() async throws -> [Shortcut] {
        try await dependencies.shortcutRepository.loadSnapshot().shortcuts
    }
}
