import Combine
import CoreGraphics
import Foundation
import GhosttyKit

/// The topology the screen draws, made from the session's.
extension TmuxTerminalScreenAdapter {
    // MARK: Topology synthesis

    static var emptyTopologySnapshot: GhosttyRuntimeSurfaceTopologySnapshot {
        GhosttyRuntimeSurfaceTopologySnapshot.empty
    }

    var topologySnapshot: GhosttyRuntimeSurfaceTopologySnapshot {
        cachedTopologySnapshot
    }

    var terminalViewportPresentationProjection: GhosttyTerminalViewportPresentationProjection {
        guard let topology = latestTopology,
              let activeWindowID = topology.activeWindowID,
              let window = topology.windows.first(where: { $0.id == activeWindowID })
        else {
            return GhosttyTerminalViewportPresentationProjection(
                windowGrid: nil,
                cellMetrics: latestViewportMeasurement?.cellMetrics,
                panes: [],
                paneLines: [],
                focusedSurfaceID: activeManagedSurface?.id,
                isServerZoomed: false,
                windowCount: latestTopology?.windows.count ?? 0
            )
        }

        let fullWindowFrame = GhosttyTerminalGridRect(
            x: 0,
            y: 0,
            columns: window.width,
            rows: window.height
        )
        let focusedPaneID = effectiveFocusedPaneID
        let panes = topology.panes
            .filter { $0.windowID == activeWindowID }
            .sorted { lhs, rhs in
                (lhs.y, lhs.x, lhs.id) < (rhs.y, rhs.x, rhs.id)
            }
            .map { pane in
                let surfaceID = identities.surfaceID(for: pane.id)
                let normalFrame = GhosttyTerminalGridRect(
                    x: pane.x,
                    y: pane.y,
                    columns: pane.width,
                    rows: pane.height
                )
                let isFocused = pane.id == focusedPaneID
                return GhosttyTerminalViewportPresentationProjection.Pane(
                    id: surfaceID,
                    normalFrame: normalFrame,
                    visibleFrame: window.zoomed
                        ? (isFocused ? fullWindowFrame : nil)
                        : normalFrame,
                    isFocused: isFocused,
                    currentCommand: pane.currentCommand,
                    currentPath: pane.currentPath
                )
            }

        return GhosttyTerminalViewportPresentationProjection(
            windowGrid: GhosttyTerminalGridSize(
                columns: window.width,
                rows: window.height
            ),
            cellMetrics: latestViewportMeasurement?.cellMetrics,
            panes: panes,
            paneLines: GhosttyPaneSeparatorLayout.lines(for: panes, outlinesFocusedPane: true),
            paneOutline: GhosttyPaneSeparatorLayout.outline(for: panes),
            focusedSurfaceID: activeManagedSurface?.id,
            isServerZoomed: window.zoomed,
            windowCount: topology.windows.count,
            paneSeparators: GhosttyPaneSeparatorLayout.segments(for: panes.compactMap { pane in
                pane.visibleFrame.map { GhosttyPaneSeparatorLayout.Pane(id: pane.id, frame: $0) }
            })
        )
    }

    func rebuildTopologySnapshot() {
        guard let topology = latestTopology else {
            cachedTopologySnapshot = Self.emptyTopologySnapshot
            return
        }

        let topLevels = topology.windows.map { window in
            let paneIDs = topology.panes
                .filter { $0.windowID == window.id }
                .sorted { lhs, rhs in
                    (lhs.y, lhs.x, lhs.id) < (rhs.y, rhs.x, rhs.id)
                }
                .map { identities.surfaceID(for: $0.id) }
            return GhosttyTopLevelSurface(
                id: identities.surfaceID(for: window.id),
                name: window.name,
                leafIDs: paneIDs,
                focusedLeafID: window.activePaneID.map { identities.surfaceID(for: $0) }
            )
        }

        cachedTopologySnapshot = GhosttyRuntimeSurfaceTopologySnapshot(
            topLevels: topLevels,
            selectedTopLevelID: topology.activeWindowID.map { identities.surfaceID(for: $0) }
        )
    }

    var runtimePhase: GhosttyTerminalRuntimePhase {
        guard let session else {
            return .failed(message: "terminal session unavailable", reason: nil)
        }
        switch session.state {
        case .attaching, .syncing:
            return .starting
        case .ready:
            return .running
        case .detached(nil):
            if let failure = session.transportFailure {
                return .failed(message: failure.message, reason: failure)
            }
            // Pre-connect; the first connect is imminent.
            return .starting
        case .detached(.some(let reason)):
            let mapped = reason.terminalDisconnectReason
            return .failed(message: mapped.message, reason: mapped)
        case .closed(let reason):
            let mapped = reason.terminalDisconnectReason
            return .failed(message: mapped.message, reason: mapped)
        }
    }

    var isTransportWritable: Bool {
        session?.state == .ready
    }

    /// The panes on their alternate screen changed: each pane's surface shows its screen from the top, with no slide.
    func setAlternatePanes(_ paneIDs: Set<TmuxPaneID>) {
        alternatePaneIDs = paneIDs
        for (paneID, managed) in managedSurfacesByPaneID {
            managed.isOnAlternateScreen = paneIDs.contains(paneID)
        }
    }

    /// The rows a full-screen program gets changed (`TmuxClientSizePolicy.rowsOnAlternateScreen`): each pane's surface
    /// shows no more of its alternate screen than those.
    func setAlternateScreenRows(_ rows: UInt32?) {
        guard rows != alternateScreenRows else { return }
        alternateScreenRows = rows
        for managed in managedSurfacesByPaneID.values {
            managed.alternateScreenRows = rows
        }
    }
}
