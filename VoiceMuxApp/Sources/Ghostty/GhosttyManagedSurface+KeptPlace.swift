import Foundation

/// The terminal's kept place (`GhosttyKeptPlace`) as the surface reads it. Every read of the scroll state and every
/// scroll of the viewport goes through `readEngineState` and `scrollEngine`, so a place put back is never missed:
/// the pane's scroll container, the one owner of the place under a finger or a coast, lays out from it
/// (`takeRestoredPlace`).
extension GhosttyManagedSurface {
    /// The place the terminal keeps across an erase of the history, as last told.
    var keptPlace: GhosttyKeptPlace { keptPlaceTracker.place }

    /// The terminal's interaction state, read now.
    func readEngineState() -> GhosttySurfaceInteractionState {
        noteRestore(keptPlaceTracker.read(controlSurface))
    }

    /// Scrolls the terminal's viewport, or its kept place while one is pending, and returns the scroll state told.
    func scrollEngine(row: UInt64, cellOffset: Double) -> GhosttySurfaceScrollState {
        noteRestore(keptPlaceTracker.scroll(controlSurface, row: row, cellOffset: cellOffset)).scrollState
    }

    /// A restored scroll state numbers the rows anew. The frame on screen was drawn before it, so its scroll state
    /// no longer says where its rows are: nothing is placed or counted by it until the next frame comes. Nor by the
    /// row a pin's return waits at (`GhosttyPaneGridScroll.pinReturnRow`), a number from before the erase that the
    /// clear left set (`resetGridScrollAfterClear`): the return is over, and the place is the terminal's own, where
    /// it put the viewport back, or the bottom for a place dropped. Ended later, by the first frame drawn away
    /// from that number, the return would count a rest from the old row against the new history's end, or never
    /// end when the place put back has that very number.
    private func noteRestore(_ state: GhosttySurfaceInteractionState) -> GhosttySurfaceInteractionState {
        #if DEBUG
        // Probe: the kept place as told changed (taken, put back or dropped). One pending arms the trace.
        let place = state.keptPlace
        let changed = GhosttyScrollTrace.noteChange(
            "kp", key: "\(place.pending)/\(place.restores)",
            "pending=\(place.pending ? 1 : 0) restores=\(place.restores) \(GhosttyScrollTrace.text(state.scrollState))"
        )
        if changed, place.pending { GhosttyScrollTrace.arm() }
        #endif
        guard keptPlaceTracker.takeStaleFrame() else { return state }
        shownFrameScroll = nil
        if gridScroll.pinReturnRow != nil { _ = updateGridScroll { $0.unpin() } }
        VoiceMuxLog.debug(.terminal, "place.renumbered", [
            "surface": ghosttyDiagnosticShortID(id), "restores": Int(state.keptPlace.restores),
            "rows_up": Int(state.scrollState.rowsAboveBottom), "total": Int(state.scrollState.total)
        ])
        return state
    }

    /// True once after the terminal put a place back: the scroll state is the restored one, and the scroll container
    /// lays out from it. Taking it clears it, so one taken with no finger or coast on the pane is dropped on purpose:
    /// with nothing to carry on, the next layout reads the restored scroll state as it reads any other.
    func takeRestoredPlace() -> Bool {
        let taken = keptPlaceTracker.takeRestore()
        #if DEBUG
        if taken {
            GhosttyScrollTrace.note("kpt", "restores=\(keptPlace.restores) \(GhosttyScrollTrace.text(scrollState))")
        }
        #endif
        return taken
    }

    /// True once after the terminal dropped a pending place (its rows never came back): the pane stays at the
    /// bottom, where the terminal left its viewport.
    func takeDroppedPlace() -> Bool {
        let dropped = keptPlaceTracker.takeDrop()
        #if DEBUG
        if dropped { GhosttyScrollTrace.note("kpd", GhosttyScrollTrace.text(scrollState)) }
        #endif
        return dropped
    }

    /// Reads the scroll state again if the terminal's kept place changed since main last read it. The renderer puts
    /// a place back under the terminal's lock before main hears of the change, and a scroll sent before main did
    /// would ask for a row by its old number.
    func refreshKeptPlace() {
        guard keptPlaceTracker.peek(controlSurface).keptPlace != keptPlace else { return }
        refreshInteractionState()
    }

    /// `resetGridScroll` for a full clear, unless the place stands: the terminal keeps it or put it back, or a
    /// finger is on the pane's scroll or its coast still runs. A reset there drops the rest and lets the next frame
    /// shrink the travel, which moves the rows the user is on.
    func resetGridScrollAfterClear() {
        refreshKeptPlace()
        let kept = keptPlaceTracker.keepsPlaceOverClear()
        let finger = readFingerState?() ?? .lifted
        #if DEBUG
        GhosttyScrollTrace.arm()
        GhosttyScrollTrace.note(
            "rst",
            "kept=\(kept ? 1 : 0) touching=\(finger.touching ? 1 : 0) coasting=\(finger.coasting ? 1 : 0)"
                + " pending=\(keptPlace.pending ? 1 : 0) \(GhosttyScrollTrace.text(scrollState))"
        )
        #endif
        guard kept || finger.touching || finger.coasting else { return resetGridScroll() }
        VoiceMuxLog.debug(.terminal, "grid.resetSkipped", [
            "surface": ghosttyDiagnosticShortID(id), "kept": kept,
            "touching": finger.touching, "coasting": finger.coasting
        ])
    }
}
