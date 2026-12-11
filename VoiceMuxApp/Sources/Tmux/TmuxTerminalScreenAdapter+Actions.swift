import Combine
import CoreGraphics
import Foundation
import GhosttyKit

/// tmux topology actions the screen asks for: focus, windows, splits, zooms and moves.
extension TmuxTerminalScreenAdapter {
    // MARK: tmux topology actions

    func reclaimActiveTmuxViewport() {
        controller?.reclaimActiveViewport()
    }

    func claimActiveTmuxViewportIfNeeded() {
        controller?.claimActiveViewportIfNeeded()
    }

    func refreshPaneMetadata(inTopLevel id: UUID) {
        guard let windowID = identities.windowID(for: id) else { return }
        controller?.requestRefreshWindowPaneMetadata(windowID: windowID)
        refreshPaneTitles()
    }

    func focusPane(_ id: UUID) -> GhosttyTerminalActionOutcome {
        guard let paneID = identities.paneID(for: id), let controller else {
            GhosttyRuntimeTrace.flowEventIfActive(
                GhosttyRuntimeTrace.paneSwitchFlow,
                event: "adapter.resolve.failed",
                fields: ["target_uuid": id.uuidString]
            )
            return .missingTarget(.pane(id))
        }
        GhosttyRuntimeTrace.flowEventIfActive(
            GhosttyRuntimeTrace.paneSwitchFlow,
            event: "adapter.resolve.ready",
            fields: [
                "pane": "\(paneID)",
                "target_uuid": id.uuidString,
            ]
        )
        if let topology = latestTopology,
           let activeWindowID = topology.activeWindowID,
           topology.panes.contains(where: {
               $0.id == paneID && $0.windowID == activeWindowID
           }),
           managedSurfacesByPaneID[paneID] != nil {
            // tmux reports no change for the pane it already has active, so a focus on it would never be confirmed
            // and would outlive the next pane tmux makes active.
            let isServerActive = topology.windows.first(where: { $0.id == activeWindowID })?.activePaneID == paneID
            pendingFocusedPaneID = isServerActive ? nil : paneID
            activeManagedPaneID = paneID
            activeManagedSurface = managedSurfacesByPaneID[paneID]
            objectWillChange.send()
        }
        session?.prepareForPaneSelection(paneID: paneID)
        controller.requestSelectPane(paneID: paneID)
        return .queued
    }

    func focusTopLevel(_ id: UUID) -> GhosttyTerminalActionOutcome {
        guard let windowID = identities.windowID(for: id), let controller else {
            return .missingTarget(.topLevel(id))
        }
        pendingFocusedPaneID = nil
        if let topology = latestTopology,
           let targetWindow = topology.windows.first(where: { $0.id == windowID }) {
            requestWindowSelection(targetWindow, in: topology, controller: controller)
        } else {
            controller.requestSelectWindow(windowID: windowID)
        }
        return .queued
    }

    func focusAdjacentTopLevel(
        _ direction: GhosttyRuntimeSelectionDirection
    ) -> GhosttyTerminalActionOutcome {
        guard
            let controller,
            let topology = latestTopology,
            !topology.windows.isEmpty,
            let activeWindowID = topology.activeWindowID,
            let activeIndex = topology.windows.firstIndex(where: { $0.id == activeWindowID })
        else {
            return .missingTarget(.adjacentTopLevel)
        }

        let targetIndex = direction.advancedIndex(
            from: activeIndex,
            count: topology.windows.count
        )
        guard targetIndex != activeIndex else {
            return .missingTarget(.adjacentTopLevel)
        }
        let targetWindow = topology.windows[targetIndex]
        requestWindowSelection(targetWindow, in: topology, controller: controller)
        return .queued
    }

    private func requestWindowSelection(
        _ targetWindow: TmuxSessionController.WindowInfo,
        in topology: TmuxSessionController.TopologySnapshot,
        controller: TmuxSessionController
    ) {
        pendingFocusedPaneID = nil
        if topology.activeWindowID != targetWindow.id,
           let targetPaneID = targetWindow.activePaneID {
            session?.prepareForPaneSelection(paneID: targetPaneID)
        }

        controller.requestSelectWindow(
            windowID: targetWindow.id,
            preferredPaneID: targetWindow.activePaneID
        )
    }

    func createTopLevel() -> GhosttyTerminalActionOutcome {
        guard let controller else { return .missingTarget(.host) }
        controller.requestNewWindow()
        return .queued
    }

    /// A new window called `name`, or tmux's automatic name when nil.
    @discardableResult
    func createTopLevel(named name: String?) -> GhosttyTerminalActionOutcome {
        guard let controller, controller.requestNewWindow(name: name) else { return .missingTarget(.host) }
        return .queued
    }

    func splitFocusedPane(
        _ direction: ghostty_action_split_direction_e
    ) -> GhosttyTerminalActionOutcome {
        guard let controller,
              let activeManagedPaneID,
              latestTopology?.panes.contains(where: { $0.id == activeManagedPaneID }) == true
        else {
            return .missingTarget(.focusedPane)
        }
        controller.requestSplit(
            paneID: activeManagedPaneID,
            direction: TmuxSessionController.SplitDirection(actionDirection: direction)
        )
        return .queued
    }

    func setFocusedPaneZoomed(_ zoomed: Bool) -> GhosttyTerminalActionOutcome {
        guard let controller,
              let activeManagedPaneID,
              let topology = latestTopology,
              let activeWindowID = topology.activeWindowID,
              topology.windows.contains(where: { $0.id == activeWindowID })
        else {
            return .missingTarget(.focusedPane)
        }
        controller.requestSetPaneZoomed(paneID: activeManagedPaneID, zoomed: zoomed)
        return .queued
    }

    func pinchZoom(_ zoomIn: Bool) -> GhosttyTerminalActionOutcome {
        guard let controller,
              let activeManagedPaneID,
              let topology = latestTopology,
              let activeWindowID = topology.activeWindowID,
              topology.panes.filter({ $0.windowID == activeWindowID }).count > 1
        else {
            return .missingTarget(.focusedPane)
        }
        controller.requestUserZoom(paneID: activeManagedPaneID, zoomed: zoomIn)
        return .queued
    }

    func resizePane(_ id: UUID, axis: GhosttyPaneResizeAxis, cells: UInt32) -> GhosttyTerminalActionOutcome {
        guard let paneID = identities.paneID(for: id), let controller else {
            return .missingTarget(.pane(id))
        }
        controller.requestResizePane(paneID: paneID, axis: axis, cells: cells)
        return .queued
    }

    func setZoomMultipaneWindowsByDefault(_ enabled: Bool) {
        controller?.setZoomMultipaneWindowsByDefault(enabled)
    }

    /// The "Predict typing" setting: GhosttyKit draws typed keys before their echo.
    func setPredictsTyping(_ enabled: Bool) {
        controller?.setPredictsTyping(enabled)
    }

    /// The session is ending: undo the zooms VoiceMux made. A runtime replaced by
    /// a new attempt skips this; the new attempt adopts them from their marks.
    func releaseZoomOwnership() {
        controller?.requestReleaseZoom()
    }

    func closePane(_ id: UUID) -> GhosttyTerminalActionOutcome {
        guard let paneID = identities.paneID(for: id), let controller else {
            return .missingTarget(.pane(id))
        }
        controller.requestClosePane(paneID: paneID)
        return .queued
    }

    func closeTopLevel(_ id: UUID) -> GhosttyTerminalActionOutcome {
        guard let windowID = identities.windowID(for: id), let controller else {
            return .missingTarget(.topLevel(id))
        }
        controller.requestCloseWindow(windowID: windowID)
        return .queued
    }

    /// The pane's index moves with it, so the titles query asks again for the menu's W:P numbers.
    func joinPane(_ id: UUID, beside target: UUID) -> GhosttyTerminalActionOutcome {
        guard let paneID = identities.paneID(for: id), let controller else {
            return .missingTarget(.pane(id))
        }
        guard let besidePaneID = identities.paneID(for: target) else {
            return .missingTarget(.pane(target))
        }
        controller.requestJoinPane(paneID: paneID, besidePaneID: besidePaneID)
        refreshPaneTitles()
        return .queued
    }

    /// Splits the window's active pane, as the menu's Split on a window that may not be the one on screen.
    func splitTopLevel(_ id: UUID, direction: ghostty_action_split_direction_e) -> GhosttyTerminalActionOutcome {
        guard let windowID = identities.windowID(for: id),
              let paneID = latestTopology?.windows.first(where: { $0.id == windowID })?.activePaneID,
              latestTopology?.panes.contains(where: { $0.id == paneID }) == true,
              let controller
        else {
            return .missingTarget(.topLevel(id))
        }
        controller.requestSplit(paneID: paneID, direction: TmuxSessionController.SplitDirection(actionDirection: direction))
        return .queued
    }

    func selectLayout(_ id: UUID, _ layout: TmuxSessionController.LayoutPreset) -> GhosttyTerminalActionOutcome {
        guard let windowID = identities.windowID(for: id), let controller else {
            return .missingTarget(.topLevel(id))
        }
        controller.requestSelectLayout(windowID: windowID, layout: layout)
        return .queued
    }

    /// The window's number changes, so the titles query, which reads each window's, asks again.
    func moveTopLevel(_ id: UUID, toIndex index: Int) -> GhosttyTerminalActionOutcome {
        guard let windowID = identities.windowID(for: id), let controller else {
            return .missingTarget(.topLevel(id))
        }
        controller.requestMoveWindow(windowID: windowID, toIndex: index)
        refreshPaneTitles()
        return .queued
    }

    /// Both windows' numbers change, so the titles query asks again.
    func swapTopLevels(_ id: UUID, with other: UUID) -> GhosttyTerminalActionOutcome {
        guard let windowID = identities.windowID(for: id), let controller else {
            return .missingTarget(.topLevel(id))
        }
        guard let otherWindowID = identities.windowID(for: other) else {
            return .missingTarget(.topLevel(other))
        }
        controller.requestSwapWindows(windowID: windowID, with: otherWindowID)
        refreshPaneTitles()
        return .queued
    }

    /// Renames a tmux window, from the menu's Rename or the agent's rename_window.
    func renameTopLevel(_ id: UUID, to name: String) -> Bool {
        guard let windowID = identities.windowID(for: id),
              latestTopology?.windows.contains(where: { $0.id == windowID }) == true,
              let controller
        else { return false }
        return controller.requestRenameWindow(windowID: windowID, name: name)
    }
}

private extension TmuxSessionController.SplitDirection {
    init(actionDirection: ghostty_action_split_direction_e) {
        switch actionDirection {
        case GHOSTTY_SPLIT_DIRECTION_LEFT: self = .left
        case GHOSTTY_SPLIT_DIRECTION_UP: self = .up
        case GHOSTTY_SPLIT_DIRECTION_DOWN: self = .down
        default: self = .right
        }
    }
}
