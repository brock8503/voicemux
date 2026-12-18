import UIKit

/// The kept terminal shown while reconnecting takes the old terminal's pane views from the screen's viewport. The
/// screen's viewport can update again as it leaves, after that hand-over; it leaves the views where they are.
extension GhosttyPaneScrollContainerView {
    /// The claiming container (`claimsSurfaceView`) that holds each surface's view; other containers leave it be.
    private static let keptViewHolders = NSMapTable<GhosttyManagedSurface, GhosttyPaneScrollContainerView>
        .weakToWeakObjects()
    /// The viewports each surface's claim held off, and how each shows it again once the claim ends.
    private static let refusedViewports = NSMapTable<GhosttyManagedSurface, KeptViewWaiters>.weakToStrongObjects()
    /// The surface each container was last asked to show, so a retry left for one it has since moved on from
    /// does nothing.
    private static let requestedSurfaces = NSMapTable<GhosttyPaneScrollContainerView, GhosttyManagedSurface>
        .weakToWeakObjects()

    /// A claim lasts until its container leaves the window: one that left no longer shows the pane, and a viewport
    /// that shows it next takes it. The kept terminal claims again at its next update, if it still shows the pane.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil, let surface = attachedSurface { _ = endKeptClaim(on: surface) }
    }

    /// Takes the pane's view as the kept terminal's, or lets it go when the kept terminal over this screen holds it:
    /// false then, and `retry` shows it here once the claim ends, as nothing else may update this viewport again
    /// (a new screen's, built in the pass that takes the kept terminal away while it fades out).
    func mayShow(_ surface: GhosttyManagedSurface, retry: @autoclosure () -> () -> Bool) -> Bool {
        Self.requestedSurfaces.setObject(surface, forKey: self)
        if claimsSurfaceView {
            Self.keptViewHolders.setObject(self, forKey: surface)
            return true
        }
        guard let holder = Self.keptViewHolders.object(forKey: surface), holder !== self else { return true }
        let waiters = Self.refusedViewports.object(forKey: surface) ?? KeptViewWaiters()
        waiters.register(ObjectIdentifier(self), retry())
        Self.refusedViewports.setObject(waiters, forKey: surface)
        if attachedSurface === surface {
            // Once a hand-over: a pane that stays blank after a reconnect traces to a claim that never ended.
            VoiceMuxLog.info(.terminal, "pane.viewHeldElsewhere", [
                "surface": ghosttyDiagnosticShortID(surface.id), "reason": "kept_terminal_holds_it"
            ])
        }
        detachSurfaceIfNeeded(surface)
        return false
    }

    /// Ends this container's claim on `surface`, if it has one. True when another container holds the view.
    func endKeptClaim(on surface: GhosttyManagedSurface) -> Bool {
        let holder = Self.keptViewHolders.object(forKey: surface)
        if holder === self {
            Self.keptViewHolders.removeObject(forKey: surface)
            if let waiters = Self.refusedViewports.object(forKey: surface) {
                Self.refusedViewports.removeObject(forKey: surface)
                // The view leaves this container in this pass; the viewport held off last that is still on screen,
                // the screen that asked for the pane most recently, takes it at the next turn.
                DispatchQueue.main.async { _ = waiters.retries.reversed().first { $0.run() } }
            }
        }
        return holder.map { $0 !== self } ?? false
    }

    /// Shows `surface` here again as this update would have, if this viewport is still on screen and was asked for
    /// nothing else since: true if it was.
    func retrying(
        _ surface: GhosttyManagedSurface, _ scale: CGFloat,
        _ scroll: ((UUID, GhosttySurfaceMouseScrollEvent) -> GhosttyMouseInputSubmissionOutcome)?,
        _ position: ((UUID, CGPoint, GhosttySurfaceKeyEvent.Mods) -> GhosttyMouseInputSubmissionOutcome)?
    ) -> () -> Bool {
        { [weak self, weak surface] in
            guard let self, let surface, self.window != nil,
                  Self.requestedSurfaces.object(forKey: self) === surface else { return false }
            _ = self.update(
                surface: surface, displayScale: scale,
                submitRouteForwardedMouseScroll: scroll, submitRouteForwardedMousePosition: position
            )
            self.setNeedsLayout()
            self.superview?.setNeedsLayout()
            return true
        }
    }

    /// Lets `old` go as this viewport moves on to `new`. Its view leaves too, unless the kept terminal or another
    /// viewport holds it: left here, `new`'s view goes over it, stays over it when the viewport comes back to `old`,
    /// and its blank cells show `old` through them.
    func leave(_ old: GhosttyManagedSurface, for new: GhosttyManagedSurface) {
        guard old !== new else { return releaseCallbacks(of: old) }
        let heldElsewhere = endKeptClaim(on: old)
        guard !heldElsewhere else { return }
        releaseCallbacks(of: old)
        guard old.view.isDescendant(of: self) else { return }
        old.view.isHidden = true
        old.view.removeFromSuperview()
    }

    func releaseCallbacks(of surface: GhosttyManagedSurface) {
        surface.onScrollStateChange = nil
        surface.onScrollToBottom = nil
        surface.readFingerState = nil
        surface.onRendererRecoveryChange = nil
        surface.onRedrawSettleChange = nil
    }
}

/// The viewports a kept terminal's claim on one surface held off, oldest first, each with how it shows the surface
/// again. A viewport refused again moves to the end.
final class KeptViewWaiters {
    private(set) var retries: [(viewport: ObjectIdentifier, run: () -> Bool)] = []

    func register(_ viewport: ObjectIdentifier, _ run: @escaping () -> Bool) {
        retries.removeAll { $0.viewport == viewport }
        retries.append((viewport, run))
    }
}
