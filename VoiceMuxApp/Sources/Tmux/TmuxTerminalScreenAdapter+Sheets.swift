import Combine
import CoreGraphics
import Foundation
import GhosttyKit

/// What the screen's selection sheets list.
extension TmuxTerminalScreenAdapter {
    // MARK: Selection sheet projections

    func createTopLevelInteractionEffect() -> GhosttyTopologyActionInteractionEffect {
        GhosttyTerminalPresentationProjector.createTopLevelInteractionEffect()
    }

    func splitFocusedPaneInteractionEffect() -> GhosttyTopologyActionInteractionEffect {
        GhosttyTerminalPresentationProjector.splitFocusedPaneInteractionEffect()
    }

    func splitTopLevelInteractionEffect(_ id: UUID) -> GhosttyTopologyActionInteractionEffect {
        GhosttyTerminalPresentationProjector.splitTopLevelInteractionEffect(id, snapshot: topologySnapshot)
    }

    func closeTopLevelInteractionEffect(_ id: UUID) -> GhosttyTopologyActionInteractionEffect {
        GhosttyTerminalPresentationProjector.closeTopLevelInteractionEffect(
            id,
            snapshot: topologySnapshot
        )
    }

    func closePaneInteractionEffect(
        _ id: UUID,
        inTopLevel topLevelID: UUID
    ) -> GhosttyTopologyActionInteractionEffect {
        GhosttyTerminalPresentationProjector.closePaneInteractionEffect(
            id,
            inTopLevel: topLevelID,
            snapshot: topologySnapshot
        )
    }

    func paneCount(topLevelID: UUID) -> Int {
        GhosttyTerminalPresentationProjector.paneCount(
            topLevelID: topLevelID,
            snapshot: topologySnapshot
        )
    }

    var topLevelNoun: GhosttyTopLevelNoun { .window }
    var supportsPaneOverview: Bool { true }

    /// The windows, each asking before it closes with its panes.
    func windowSelectionSheetRenderProjection() -> GhosttyWindowSelectionSheetRenderProjection {
        let projection = GhosttyTerminalPresentationProjector.windowSelectionSheetRenderProjection(
            snapshot: topologySnapshot
        )
        let leaves = Dictionary(
            uniqueKeysWithValues: topologySnapshot.topLevels.map { ($0.id, $0.leafIDs) }
        )
        return GhosttyWindowSelectionSheetRenderProjection(
            windows: projection.windows.map { window in
                var window = window
                // Any of its panes knows the window's number.
                window.tmuxIndex = (leaves[window.id] ?? []).lazy
                    .compactMap { self.identities.paneID(for: $0).flatMap { self.paneIndexes[$0] } }.first?.window
                let number = window.tmuxIndex ?? window.displayIndex
                let panes = window.paneCount == 1 ? "1 pane" : "\(window.paneCount) panes"
                window.closeConfirmation = GhosttyCloseConfirmation(
                    title: "Close Window?",
                    message: "This will close Window \(number) and \(panes).",
                    action: "Close Window \(number)"
                )
                window.renameField = TerminalRenameField(name: window.displayName, placeholder: "Window name")
                return window
            },
            selectedWindowID: projection.selectedWindowID,
            previewLeafIDs: capturablePreviewLeafIDs(projection.previewLeafIDs)
        )
    }

    private func capturablePreviewLeafIDs(_ prioritizedLeafIDs: [UUID]) -> [UUID] {
        guard let session else { return [] }
        return prioritizedLeafIDs.filter { leafID in
            guard let paneID = identities.paneID(for: leafID) else { return false }
            return session.surfacesByPaneID[paneID] != nil
        }
    }

    /// The window's panes, each asking before it closes.
    func paneSelectionSheetRenderProjection(
        topLevelID: UUID
    ) -> GhosttyPaneSelectionSheetRenderProjection {
        let selectedTopLevelID = topologySnapshot.selectedTopLevelID
        let untitled = GhosttyTerminalPresentationProjector.paneSelectionSheetRenderProjection(
            topLevelID: topLevelID,
            snapshot: topologySnapshot,
            viewport: selectedTopLevelID == topLevelID
                ? terminalViewportPresentationProjection
                : nil
        )
        let titled = untitled.panes.map { pane in
            let paneID = identities.paneID(for: pane.id)
            // Another window's panes have no viewport, so take what they run and where from tmux's own list, or
            // they show as "Pane 1" there and as "bash" once their window is current.
            let info = paneID.flatMap { id in latestTopology?.panes.first { $0.id == id } }
            var pane = GhosttyPaneSelectionSheetRenderProjection.Pane(
                id: pane.id,
                frame: pane.frame,
                currentCommand: pane.currentCommand.isEmpty ? info?.currentCommand ?? "" : pane.currentCommand,
                currentPath: pane.currentPath.isEmpty ? info?.currentPath ?? "" : pane.currentPath,
                closeConfirmation: nil,
                renameField: pane.renameField
            )
            pane.title = paneID.flatMap { paneTitles[$0] }
            pane.renameField = TerminalRenameField(name: pane.title ?? "", placeholder: "Pane name")
            pane.tmuxIndex = paneID.flatMap { paneIndexes[$0]?.pane }
            pane.agentState = paneID.flatMap { paneAgentStates[$0] }
            return pane
        }
        let lone = titled.count == 1
        return GhosttyPaneSelectionSheetRenderProjection(
            panes: titled.map { pane in
                var pane = pane
                pane.closeConfirmation = Self.paneCloseConfirmation(isOnlyPane: lone)
                return pane
            },
            selectedPaneID: untitled.selectedPaneID,
            isServerZoomed: untitled.isServerZoomed
        )
    }

    private static func paneCloseConfirmation(isOnlyPane: Bool) -> GhosttyCloseConfirmation {
        GhosttyCloseConfirmation(
            title: "Close this pane?",
            message: isOnlyPane
                ? "Anything running in it stops. This is the only pane in the window, so closing it can close the window too."
                : "Anything running in it stops.",
            action: "Close Pane"
        )
    }
}
