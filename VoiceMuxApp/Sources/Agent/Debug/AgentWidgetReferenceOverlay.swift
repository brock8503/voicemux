#if DEBUG
import ElevenLabs
@_spi(Experimental) import ElevenLabsWidget
import SwiftUI

/// The ElevenLabs SDK's own chat widget over the terminal, wired to VoiceMux's tools, so the team can compare
/// the reference UI with VoiceMux's agent UI. Removing it tears down the widget's client.
struct AgentWidgetReferenceOverlay: View {
    let configuration: AgentConfiguration?
    let tools: AgentWidgetToolBridge
    let appSecret: @MainActor @Sendable () async -> String?

    @Environment(\.voicemuxAppTheme) private var theme

    var body: some View {
        if let configuration, !configuration.agentID.isEmpty {
            ChatWidget(
                mode: .voiceOrTextOnly(
                    voice: voiceAuth(configuration),
                    textOnly: textAuth(configuration)),
                widgetConfig: widgetConfig,
                onClientToolCall: { [tools] in await tools.handle($0) }
            )
            .id(configuration.agentID)
        } else {
            Text("Set up the agent in Settings first.")
                .font(VoiceMuxFont.font(.footnote))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(VoiceMuxAppPalette.rowSurface, in: Capsule())
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(.top, 8)
                .padding(.trailing, 12)
                .accessibilityIdentifier("agent.debug.widget.note")
        }
    }

    private var widgetConfig: ChatWidgetConfig {
        var strings = ChatWidgetStrings.default
        strings.openChatLabel = "Open agent widget"
        let fill = AgentAccent.fill.color(for: theme)
        return ChatWidgetConfig(
            strings: strings,
            theme: ChatWidgetTheme(
                border: VoiceMuxAppPalette.separator.color(for: theme),
                orbPrimary: fill,
                orbSecondary: fill.opacity(0.45)))
    }

    private func voiceAuth(_ configuration: AgentConfiguration) -> ConversationAuth.Voice {
        guard configuration.tokenEndpoint != nil else { return .publicAgent(id: configuration.agentID) }
        let provider = AgentTokenProvider()
        let appSecret = appSecret
        return .conversationToken {
            try await provider.token(for: configuration, appSecret: await appSecret())
        }
    }

    private func textAuth(_ configuration: AgentConfiguration) -> ConversationAuth.TextOnly {
        guard configuration.tokenEndpoint != nil else { return .publicAgent(id: configuration.agentID) }
        let provider = AgentTokenProvider()
        let appSecret = appSecret
        return .signedWebSocketURL(mint: {
            let credentials = try await provider.credentials(for: configuration, appSecret: await appSecret())
            guard let url = credentials.signedURL else { throw AgentConfigurationError.tokenRequestFailed(status: nil) }
            return url
        })
    }
}
#endif
