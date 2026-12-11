import Combine
import CoreGraphics
import Foundation
import GhosttyKit

/// The screen's view of the session: its presentation, interaction, scroll positions and failures.
extension TmuxTerminalScreenAdapter: GhosttyTerminalScreenModeling {
    func prepareInitialViewport(
        size: CGSize,
        scale: CGFloat,
        claimActiveViewport: Bool
    ) {
        initialViewportHandler?(size, scale, claimActiveViewport)
    }

    var terminalScreenPresentationProjection: GhosttyTerminalScreenPresentationProjection {
        GhosttyTerminalPresentationProjector.terminalScreenPresentationProjection(
            phase: runtimePhase,
            transportWritable: isTransportWritable,
            commandFailureMessage: commandFailure.failureMessage,
            debugStatus: stateTraceLabel,
            registryDebugSummary: "tmux session stack",
            presentedSurfaceID: activeManagedSurface?.id,
            snapshot: topologySnapshot,
            viewportProjection: terminalViewportPresentationProjection,
            selectedPanePresentation: session?.presentation(for: effectiveFocusedPaneID) ?? .pending,
            isShown: session?.isSelected ?? false,
            sessionHasDrawn: session?.hasDrawnAPane ?? false
        )
    }

    var terminalInteractionProjection: GhosttyTerminalInteractionProjection {
        GhosttyTerminalPresentationProjector.terminalInteractionProjection(
            phase: runtimePhase,
            presentedSurfaceID: activeManagedSurface?.id,
            snapshot: topologySnapshot,
            selectedPanePresentation: session?.presentation(for: effectiveFocusedPaneID) ?? .pending
        )
    }

    /// Where each pane on screen is scrolled, for a reconnect's new terminal to open at the same place.
    func scrollPositionsByPane() -> [TmuxPaneID: GhosttyKeptScrollAnchor] {
        managedSurfacesByPaneID.mapValues(\.keptScrollAnchor)
    }

    /// Opens each pane at the position the previous terminal of the same pane had; panes it had no position
    /// for stay at the bottom. Returns true while some pane's rows are still to come (its history hasn't come
    /// back yet); `whenSettled` is then called once every such pane has them on screen, or has stopped waiting.
    @discardableResult
    func restoreScrollPositions(
        _ positions: [TmuxPaneID: GhosttyKeptScrollAnchor],
        whenSettled: @escaping (GhosttyManagedSurface.AnchorSettlement) -> Void = { _ in }
    ) -> Bool {
        var awaiting: [TmuxPaneID: GhosttyManagedSurface] = [:]
        for (paneID, position) in positions {
            guard let surface = managedSurfacesByPaneID[paneID] else { continue }
            if surface.restore(position) { awaiting[paneID] = surface }
        }
        guard !awaiting.isEmpty else { return false }
        var remaining = Set(awaiting.keys)
        // Released if any pane stopped waiting without its rows; found only when every one found them.
        var outcome = GhosttyManagedSurface.AnchorSettlement.found
        for (paneID, surface) in awaiting {
            surface.onAnchorSettled = { [weak surface] settlement in
                surface?.onAnchorSettled = nil
                guard remaining.remove(paneID) != nil else { return }
                if case .released = settlement { outcome = settlement }
                if remaining.isEmpty { whenSettled(outcome) }
            }
        }
        return true
    }

    var terminalManagedSurfaceLookup: GhosttyManagedSurfaceLookup {
        GhosttyManagedSurfaceLookup { [weak self] id in
            self?.managedSurface(for: id)
        }
    }

    var commandFailureEvent: GhosttyTerminalCommandFailureEvent? {
        commandFailure.event
    }

    var stateTraceLabel: String {
        guard let session else { return "released" }
        return switch session.state {
        case .detached: "detached"
        case .attaching: "attaching"
        case .syncing: "syncing"
        case .ready: "ready"
        case .closed: "closed"
        }
    }

    func setViewportStabilityHint(stable: Bool) {
        viewportStabilityHandler?(stable)
    }

    func noteBottomCover(_ points: CGFloat) {
        bottomCoverHandler?(points)
    }
}
