import GhosttyKit
import SwiftUI
import UIKit

extension GhosttySurfaceScreen {
    /// Gives the agent's sheet this screen's location and menu while it is the one selected, and takes them back
    /// when it isn't.
    func publishLocation() {
        guard let locationBridge else { return }
        guard isSelected else {
            locationBridge.withdraw(owner: presentation.workspaceID)
            return
        }
        locationBridge.publish(
            owner: presentation.workspaceID,
            location: navigationLocation,
            opensPanes: navigationLocationPanesAction != nil,
            topLevelNoun: model.topLevelNoun,
            menu: TerminalLocationBridge.Menu(
                level: { part in
                    let level = navigationMenuLevel(for: part)
                    if level != nil { prepareNavigationMenu() }
                    return level
                },
                view: { level, maxHeight, availableWidth, opensAtTop, onClose in
                    AnyView(TerminalNavigationMenu(
                        context: navigationContext(),
                        topology: navigationTopology,
                        level: level,
                        onClose: onClose,
                        maxHeight: maxHeight,
                        availableWidth: availableWidth,
                        opensAtTop: opensAtTop,
                        onTextInputChange: { isNavigationTextInputPresented = $0 }
                    ))
                }
            ),
            windowOutline: AgentOutline.windowTab(in: shownAgentOutlines)
        ) { part in
            openNavigationMenu(from: part)
        }
    }

    /// The level `part` of the title opens the menu at; nil for the pane part without a pane overview.
    func navigationMenuLevel(for part: GhosttyLocationTitlePart) -> TerminalNavigationMenuLevel? {
        switch part {
        case .session:
            navigationContext().currentServerID.map { .sessions($0) } ?? .servers
        case .window:
            .windows
        case .menu:
            navigationContext().history.buttonLevel
        case .pane:
            model.supportsPaneOverview
                ? model.windowSelectionSheetRenderProjection().windows.first(where: \.isSelected).map {
                    .panes(windowID: $0.id)
                }
                : nil
        }
    }

    /// What opening the menu asks of the terminal first: the active viewport claimed, and the shown window's
    /// panes asked about again.
    private func prepareNavigationMenu() {
        model.claimActiveTmuxViewportIfNeeded()
        if let windowID = model.windowSelectionSheetRenderProjection().windows.first(where: \.isSelected)?.id {
            model.refreshPaneMetadata(inTopLevel: windowID)
        }
    }

    /// Opens the menu at the level of `part` of the title, as tapping that part does.
    func openNavigationMenu(from part: GhosttyLocationTitlePart) {
        switch part {
        case .session:
            showNavigationMenu(
                at: navigationContext().currentServerID.map { .sessions($0) } ?? .servers, from: .session
            )
        case .window:
            showNavigationMenu(at: .windows, from: .window)
        case .pane:
            navigationLocationPanesAction?()
        case .menu:
            showNavigationMenu(at: navigationContext().history.buttonLevel, from: .menu)
        }
    }

    /// "session › window › pane" for the top row's title, the agent's sheet and the previews: after a reconnect the
    /// session's last location until this terminal knows its own (`GhosttyCarriedLocation`).
    var navigationLocation: TerminalLocationTitle {
        let live = liveNavigationLocation
        return GhosttyCarriedLocation.shown(
            live: live,
            liveKnown: GhosttyCarriedLocation.isKnown(live, hasPaneNames: model.hasPaneNames),
            waitEnded: GhosttyCarriedLocation.isWaitOver(
                timedOut: isLocationWaitOver, namesUnreadable: model.paneNamesReadFailed,
                lastScreenBehindCard: showsLastScreenBehindCard
            ),
            carried: reconnectCarryover.lastLocation
        )
    }

    /// Keeps this terminal's location for the next reconnect once it is whole.
    func keepKnownLocation() {
        let live = liveNavigationLocation
        guard GhosttyCarriedLocation.isKnown(live, hasPaneNames: model.hasPaneNames) else { return }
        reconnectCarryover.keepLocation(live)
    }

    /// "session › window › pane" as this terminal knows it; the pane segment for tmux only.
    var liveNavigationLocation: TerminalLocationTitle {
        let window = TerminalNavigationProjection.windows(model.windowSelectionSheetRenderProjection())
            .first(where: \.isCurrent)
        let panes = window.map {
            TerminalNavigationProjection.panes(model.paneSelectionSheetRenderProjection(topLevelID: $0.id))
        } ?? []
        return TerminalLocationTitle.make(
            sessionName: presentation.sessionName, window: window, panes: panes, showsPane: model.supportsPaneOverview
        )
    }

    /// Opens the menu on the current window's panes, from the title's pane segment; nil without one.
    var navigationLocationPanesAction: (() -> Void)? {
        guard model.supportsPaneOverview,
              let windowID = model.windowSelectionSheetRenderProjection().windows.first(where: \.isSelected)?.id
        else { return nil }
        return { showNavigationMenu(at: .panes(windowID: windowID), from: .pane) }
    }

    /// Opens the menu at `level`. With the menu already open, a tap on another part of the title swaps it to
    /// that part's level at once; a tap on the part that opened it closes it.
    private func showNavigationMenu(at level: TerminalNavigationMenuLevel = .windows, from source: GhosttyLocationTitlePart? = nil) {
        if isNavigationMenuPresented, source != nil {
            if source == navigationMenuSource {
                closeNavigationMenu()
            } else {
                navigationMenuSource = source
                withAnimation(.snappy(duration: 0.16)) { navigationMenuLevel = level }
            }
            return
        }
        navigationMenuSource = source
        let present = {
            guard !composer.isSubmitting else { return }
            prepareNavigationMenu()
            navigationMenuLevel = level
            withAnimation(.snappy(duration: 0.22)) { isNavigationMenuPresented = true }
        }
        // Over the agent's drawer the menu opens in place, above the drawer, which stays up: the terminal takes
        // touches above it. Anything else docks the agent first.
        if isAgentDrawerBelowTopRow {
            present()
        } else {
            presentAfterDockingAgent(present)
        }
    }

    /// The agent's sheet is up at the drawer's height, with this screen's top row fully shown above it.
    private var isAgentDrawerBelowTopRow: Bool {
        agentSheetEdge?.top != nil && topChromeOpacity == 1
    }

    /// After Back, the title tints the part whose own menu now shows, as a tap on that part would.
    private func tintTitlePart(for level: TerminalNavigationMenuLevel) {
        navigationMenuSource = level.titlePart(
            keeping: navigationMenuSource,
            openedAt: navigationMenuSource.flatMap(navigationMenuLevel(for:)),
            currentWindowID: model.windowSelectionSheetRenderProjection().windows.first(where: \.isSelected)?.id
        )
    }

    /// Closes at once: a row can take the app off this screen, and a removal still animating there would leave
    /// its tap-catching layer behind for the next visit.
    func closeNavigationMenu() {
        isNavigationMenuPresented = false
    }

    @ViewBuilder
    func navigationMenuLayer() -> some View {
        if isNavigationMenuPresented {
            // This layer ends at the toolbar's top, keyboard or not: the menu takes only the height above it.
            GeometryReader { proxy in
            ZStack(alignment: .topTrailing) {
                // A tap outside the menu closes it.
                Color.black.opacity(0.001)
                    .ignoresSafeArea()
                    .onTapGesture { closeNavigationMenu() }
                    .accessibilityHidden(true)
                TerminalNavigationMenu(
                    context: navigationContext(),
                    topology: navigationTopology,
                    level: $navigationMenuLevel,
                    onClose: closeNavigationMenu,
                    // Above the agent's drawer, when it is up, as well as the toolbar.
                    maxHeight: min(
                        proxy.size.height,
                        (agentSheetEdge?.top).map { $0 - proxy.frame(in: .global).minY } ?? .infinity
                    ) - 56 - 8,
                    availableWidth: proxy.size.width,
                    opensAtTop: navigationMenuSource == .menu,
                    onTextInputChange: { isNavigationTextInputPresented = $0 }
                )
                .onChange(of: navigationMenuLevel) { _, level in tintTitlePart(for: level) }
                // Asks tmux again every two seconds while open, so the panes' agent dots follow their agents.
                .task {
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(2))
                        guard !Task.isCancelled else { return }
                        if let windowID = model.windowSelectionSheetRenderProjection().windows.first(where: \.isSelected)?.id {
                            model.refreshPaneMetadata(inTopLevel: windowID)
                        }
                    }
                }
                .padding(.top, 56)
                .padding(.trailing, 12)
                .transition(.asymmetric(
                    insertion: .scale(scale: 0.85, anchor: .topTrailing).combined(with: .opacity),
                    removal: .identity
                ))
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topTrailing)
            }
        }
    }

    private var navigationTopology: TerminalNavigationTopology {
        let windows = TerminalNavigationProjection.windows(model.windowSelectionSheetRenderProjection())
        let currentWindowID = windows.first(where: \.isCurrent)?.id
        return TerminalNavigationTopology(
            sessionName: presentation.sessionName,
            windowNoun: model.topLevelNoun,
            windows: windows,
            panes: { id in TerminalNavigationProjection.panes(model.paneSelectionSheetRenderProjection(topLevelID: id)) },
            isPaneZoomed: currentWindowID.map { model.paneSelectionSheetRenderProjection(topLevelID: $0).isServerZoomed } ?? false,
            canCreateWindow: true,
            selectWindow: { id in
                guard id != currentWindowID else { return }
                _ = model.focusTopLevel(id)
                refocusSystemKeyboardIfActive()
            },
            selectPane: { id in selectPaneFromNavigationMenu(id) },
            createWindow: createTopLevelFromNavigationMenu,
            splitPane: { windowID, downward in
                splitTopLevelFromMenu(
                    windowID,
                    direction: downward ? GHOSTTY_SPLIT_DIRECTION_DOWN : GHOSTTY_SPLIT_DIRECTION_RIGHT,
                    event: downward ? "ui.menu.splitDown" : "ui.menu.splitRight"
                )
            },
            zoomPane: { _, zoomed in setFocusedPaneZoomedFromNavigationMenu(zoomed) },
            renameWindow: { id, name in _ = model.renameTopLevel(id, to: name) },
            renamePane: { id, name in _ = model.renamePane(id, to: name) },
            closeWindow: closeTopLevelFromNavigationMenu,
            closePane: { id, windowID in closePaneFromNavigationMenu(id, topLevelID: windowID) },
            movePane: { id, besideID in
                Self.queuedOrLogged(model.joinPane(id, beside: besideID), "menu.movePane.missingTarget")
            },
            selectLayout: { id, layout in
                Self.queuedOrLogged(model.selectLayout(id, layout), "menu.selectLayout.missingTarget")
            },
            moveWindow: { id, move in
                Self.queuedOrLogged(model.moveTopLevel(id, move), "menu.moveWindow.missingTarget")
            },
            renameSession: { name in await model.renameSession(to: name) },
            otherClientCount: { await model.otherClientCount() },
            detachOtherClients: { await model.detachOtherClients() },
            closeSession: { [onCloseSession] in
                // Its terminal closes only once the session is gone; a session tmux kept stays on screen.
                Task { @MainActor in
                    if await model.closeSession() { onCloseSession() }
                }
            },
            paneMoveFailures: model.paneMoveFailures
        )
    }

    private func createTopLevelFromNavigationMenu() {
        GhosttyRuntimeTrace.flowBegin(
            "tmux.newWindow",
            event: "ui.tap.newWindow",
            fields: [
                "topLevelsBefore": "\(model.terminalInteractionProjection.windowCount)",
                "workspaceID": presentation.workspaceID.uuidString,
            ]
        )
        let effect = model.createTopLevelInteractionEffect()
        performTopologyActionInteraction(effect) {
            model.createTopLevel()
        }
    }

    func closeTopLevelFromNavigationMenu(_ id: UUID) {
        let effect = model.closeTopLevelInteractionEffect(id)
        performTopologyActionInteraction(effect) {
            model.closeTopLevel(id)
        }
    }

    /// The menu's Split, on the window it was chosen for: that window's active pane, not the pane on screen.
    private func splitTopLevelFromMenu(
        _ topLevelID: UUID,
        direction: ghostty_action_split_direction_e,
        event: String
    ) {
        GhosttyRuntimeTrace.flowBegin(
            "tmux.splitPane",
            event: event,
            fields: [
                "panesBefore": "\(model.paneCount(topLevelID: topLevelID))",
                "workspaceID": presentation.workspaceID.uuidString,
            ]
        )
        let effect = model.splitTopLevelInteractionEffect(topLevelID)
        let outcome = performTopologyActionInteraction(effect) {
            model.splitTopLevel(topLevelID, direction: direction)
        }
        Self.queuedOrLogged(outcome, "menu.splitPane.missingTarget")
    }

    /// Whether the menu's action went to tmux; a target gone from the terminal at the tap is logged by `event`, as
    /// the menu has already closed or moved on and nothing else would tell.
    @discardableResult
    private static func queuedOrLogged(_ outcome: GhosttyTerminalActionOutcome, _ event: StaticString) -> Bool {
        guard case .missingTarget = outcome else { return true }
        VoiceMuxLog.info(.terminal, event)
        return false
    }

    private func selectPaneFromNavigationMenu(_ id: UUID) {
        GhosttyRuntimeTrace.flowBegin(
            GhosttyRuntimeTrace.paneSwitchFlow,
            event: "ui.tap.pane",
            fields: [
                "target_uuid": id.uuidString,
                "wall_ns": "\(GhosttyRuntimeTrace.wallNanos())",
                "workspace_id": presentation.workspaceID.uuidString,
            ]
        )
        guard model.focusPane(id).isHandled else {
            GhosttyRuntimeTrace.flowEndIfActive(
                GhosttyRuntimeTrace.paneSwitchFlow,
                event: "ui.select.rejected",
                fields: ["target_uuid": id.uuidString]
            )
            return
        }
        GhosttyRuntimeTrace.flowEventIfActive(
            GhosttyRuntimeTrace.paneSwitchFlow,
            event: "ui.select.queued",
            fields: ["target_uuid": id.uuidString]
        )
        refocusSystemKeyboardIfActive()
    }

    func closePaneFromNavigationMenu(_ id: UUID, topLevelID: UUID) {
        let effect = model.closePaneInteractionEffect(id, inTopLevel: topLevelID)
        performTopologyActionInteraction(effect) {
            model.closePane(id)
        }
    }

    private func setFocusedPaneZoomedFromNavigationMenu(_ zoomed: Bool) {
        _ = model.setFocusedPaneZoomed(zoomed)
    }
}
