import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension VoiceMuxWorkspaceShell {
    var activeTerminalLayer: some View {
        ZStack {
            ForEach(model.activeTerminalScreenEntries) { entry in
                let isSelected = selectedTerminalID == entry.id
                let isVisible = visibleTerminalID == entry.id
                ActiveTerminalSessionView(
                    entry: entry,
                    isSelected: isSelected,
                    // Settings counts too: under it, the composer must not take the keyboard back when another
                    // sheet (the share sheet) takes first responder.
                    isAppSheetPresented: (isSessionSwitcherPresented || model.connectionSetup != nil
                        || isTerminalSettingsPresented) && isSelected,
                    composer: composer,
                    shortcutStore: shortcutStore,
                    onReconnect: {
                        model.reconnectActiveSession(entry.id, source: .manualButton)
                    },
                    onCloseSession: {
                        model.disconnectActiveSession(entry.id)
                    },
                    onRestartSession: {
                        model.reconnectActiveSession(entry.id, source: .restart)
                    },
                    onUpdateCredentials: {
                        Task {
                            await model.beginCredentialRepair(for: entry.id)
                        }
                    },
                    onEditServer: {
                        Task {
                            await model.beginServerRepair(for: entry.id)
                        }
                    },
                    onTrustHostKey: {
                        model.trustHostKeyAndReconnect(entry.id)
                    },
                    onReconnectedScreenDrawn: {
                        model.handleReconnectedScreenDrawn(entry.id)
                    },
                    onTextPinch: { pinch in
                        model.handleTerminalTextPinch(entry.id, pinch)
                    },
                    onShowSessions: showSessions,
                    onShowLibrary: {
                        // The terminal gives up the keyboard once Home replaces it, as the screen decides;
                        // a resign here as well would be taken back while the terminal is still on screen.
                        Task { await model.showLibrary() }
                    },
                    navigationContext: { navigationContext }
                )
                .id(entry.instanceID)
                .opacity(isVisible ? 1 : 0)
                .allowsHitTesting(isSelected)
                .accessibilityHidden(!isSelected)
                .zIndex(isVisible ? 1 : 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #if DEBUG || VOICEMUX_LIVE_UI_TESTING
        .overlay(alignment: .topLeading) {
            // The Sessions button sits under the drawer's medium detent; UI tests reach the same path here.
            if selectedTerminalID != nil, AgentDebugProbeModel.isActive {
                Button(action: showSessions) {
                    Color.clear
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show sessions")
                .accessibilityIdentifier("agent.debug.show-sessions")
                .padding(.top, 160)
            }
        }
        .overlay(alignment: .topLeading) {
            // Asks for the server's sign-in to be fixed, as a tool opening a session can, from above the drawer.
            if let selectedTerminalID, AgentDebugProbeModel.isActive {
                Button {
                    Task { await model.beginServerRepair(for: selectedTerminalID) }
                } label: {
                    Color.clear
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Fix server sign-in")
                .accessibilityIdentifier("agent.debug.repair-server")
                .padding(.top, 220)
            }
        }
        #endif
        #if DEBUG
        .overlay {
            if selectedTerminalID != nil, model.usesSDKWidget {
                AgentWidgetReferenceOverlay(
                    configuration: model.agentConfiguration,
                    tools: model.agentWidgetToolBridge,
                    appSecret: { await model.agentAppSecretForWidget() }
                )
                // The terminal's bottom toolbar sits at the foot of the screen; keep the widget's launcher above it.
                .padding(.bottom, GhosttyKeyboardChromeSizing.baselineHeight + 8)
            }
        }
        #endif
        // The terminal screen shows the agent's dock above its toolbar keys; the SDK widget replaces it.
        .environment(\.agentDockSession, usesSDKWidget ? nil : model.agent)
        .environment(\.agentDockApprovals, usesSDKWidget ? nil : model.approvalCoordinator)
        // Expanding the dock opens the drawer over the terminal, which stays usable above its medium detent; voice
        // is the same sheet at full height, and can show anywhere, Home included.
        .agentSheet(
            session: model.agent,
            theme: shownTerminalTheme,
            // Over a terminal, or on Home, where it collapses to the Ask bar.
            isDrawerAvailable: (selectedTerminalID != nil || isHomeShown) && !usesSDKWidget
                && !isSessionSwitcherPresented && model.connectionSetup == nil,
            isVoiceAvailable: !usesSDKWidget && !isSessionSwitcherPresented && model.connectionSetup == nil,
            docking: agentDrawerDocking,
            voice: AgentSheetVoice(
                audio: model.agentAudio,
                context: model.agentContext,
                approvals: model.approvalCoordinator,
                terminal: agentVoiceTerminal,
                activity: model.router.activity
            ),
            approvalCard: { [cards = model.approvalCards] record in
                AnyView(AgentApprovalCardSlot(record: record, store: cards))
            }
        )
        // The pane or window the request under review, or a running tool, acts on is outlined in the terminal
        // behind the drawer; an action out of sight is named in the dock, or in the drawer while it is up, so
        // outside the drawer's sheet.
        // With no agent set up, the drawer offers to set one up.
        .environment(\.agentSetUp, isAgentSetUp ? nil : AgentSetUpAction(
            isUnreadable: model.agentConfigurationUnreadable,
            open: { openAgentSettings() },
            tryReading: { Task { await model.reloadAgentConfiguration() } }
        ))
        .modifier(AgentHighlightSource(model: model.agentHighlights) { activity in
            Task { await model.showAgentActivity(activity) }
        })
        .environment(\.logExportSessions, { [model] in model.logExportSessionLines() })
        // Offers starting voice to the dock, the drawer and the Ask bar.
        .agentVoiceMode(audio: model.agentAudio, docking: agentDrawerDocking)
        .environment(\.agentCheckIn, model.agentCheckIn)
        // Outside the agent's sheet, so the drawer and the voice screen see the calls too.
        .modifier(AgentActionsSource(tracker: model.router.activity))
        // The selected terminal screen's location, for the top of the agent's sheet, which is presented out here.
        .environment(locationBridge)
    }

    /// Where the voice screen's "!" control and escape go: the drawer, over the terminal on screen
    /// or on Home, which hosts it too. Only with neither shown (the app still loading) does the terminal kept
    /// behind open first.
    private var agentVoiceTerminal: AgentVoiceTerminal {
        if selectedTerminalID != nil || isHomeShown { return .shown }
        guard let id = visibleTerminalID else { return AgentVoiceTerminal(isShown: false, open: nil) }
        return AgentVoiceTerminal(isShown: false, open: { model.showActiveSession(id) })
    }

    /// A server's session names in the order `open_session` looks for one: its open sessions, then the tmux
    /// sessions discovery found.
    func agentSessionNameTiers(_ serverID: SavedServer.ID) -> [[String]] {
        let discovery = model.sessionDiscovery(for: serverID)
        return [
            model.activeSessions.filter { $0.target.server.id == serverID }.map(\.target.workspace.sessionName),
            discovery.tmux.sessions.map(\.name)
        ]
    }
}

/// Hands the terminal what it outlines for the agent: `AgentHighlightModel.highlights`, the one source of
/// `\.agentHighlights`, which merges the request under review with the tool calls running or just run; the
/// action it runs out of sight, for the chip, with `jump` to go there; and the key of the shown window's tab.
private struct AgentHighlightSource: ViewModifier {
    @ObservedObject var model: AgentHighlightModel
    let jump: @MainActor (AgentOffscreenActivity) -> Void

    func body(content: Content) -> some View {
        content
            .environment(\.agentHighlights, model.highlights)
            .environment(\.agentOffscreenActivity, model.offscreenActivity)
            .environment(\.agentShownWindowKey, model.shownWindowKey)
            .environment(\.agentActivityJump, jump)
    }
}
