extension GhosttyManagedSurface {
    /// A held place's search: how far it goes, and whether it looked at rows away from where it started.
    struct AnchorSearch {
        /// How far the search goes, in screens: a reconnect's place looks further than a cleared one.
        var screens: Int
        /// Whether the search looked at rows away from where it started: the renderer may have drawn a look, so the
        /// frame over the search stays until the place is drawn again, even when the search ends where it began.
        private(set) var looked = false

        init(screens: Int) {
            self.screens = screens
        }

        /// Starts a search at `offset`, forgetting what an earlier one looked at; returns `offset`.
        mutating func begin(at offset: UInt64) -> UInt64 {
            looked = false
            return offset
        }

        /// The rows of Ghostty's history looks away from the place moved the viewport to, from the first look after
        /// a frame drawn where the viewport was (`drewLook`).
        private(set) var lookRows: Set<UInt64> = []

        /// Notes a look at the screen of rows at `row`, `away` when it isn't where the search started.
        mutating func look(at row: UInt64, away: Bool) {
            looked = looked || away
            if away { lookRows.insert(row) }
        }

        /// Whether a frame drawn at `offset` is one of a look's, the viewport having gone on to `viewport`: it shows
        /// neither the place nor where Ghostty keeps the viewport. The renderer can draw a look under the frame held
        /// over the search, and that frame can reach the screen after the hold: taken as the follow limit's stop, it
        /// dropped the rest in the tall grid and the pane went to its bottom. A frame drawn where the viewport is
        /// ends the looks, as those after it are drawn over.
        mutating func drewLook(at offset: UInt64, viewport: @autoclosure () -> UInt64) -> Bool {
            guard !lookRows.isEmpty else { return false }
            let viewport = viewport()
            if offset == viewport { lookRows.removeAll() }
            return offset != viewport && lookRows.contains(offset)
        }
    }

    /// A frame of the renderer's drawn at `scroll` is on screen (`rendererShowedFrame(scroll:)`), unless it is one of
    /// a search's looks, the viewport having gone on (`AnchorSearch.drewLook`): nothing is taken from that one. True
    /// when the rest moved.
    @discardableResult
    func rendererShowedFrame(drawnAt scroll: GhosttySurfaceScrollState?) -> Bool {
        if let scroll, anchorSearch.drewLook(at: scroll.offset, viewport: viewportOffset) { return false }
        return rendererShowedFrame(scroll: scroll)
    }

    /// The top rows a rest keeps its place by (`readScrolledAnchor`): the rows at the scroll position main last read,
    /// which is the place main shows. Behind the feed (`isViewportBehindFeed`) Ghostty's rows are the bottom's, which
    /// the clear's search would find and put on screen (the pane at its bottom for a repaint where a flick settled,
    /// with main stalled): the place is then kept by its rows above the bottom alone, as one whose rows can't be read.
    func keptPlaceTopRows() -> [String] {
        guard !isViewportBehindFeed else {
            VoiceMuxLog.debug(.terminal, "place.readBehindFeed", ["surface": ghosttyDiagnosticShortID(id)])
            return []
        }
        return visibleTopRows()
    }

    /// Main is behind the feed: Ghostty's viewport is no longer at the row main last read, as a clear's erased history
    /// sent it to its bottom before main heard of the clear. Output alone doesn't move a scrolled-up viewport's row,
    /// only its total, so it isn't counted. A refresh of the kept place (`refreshScrolledAnchor`) then keeps the one
    /// it has, whose rows and count above the bottom were read together.
    var isViewportBehindFeed: Bool {
        viewportOffset != scrollState.offset
    }

    /// The row Ghostty's viewport is at now, read from the terminal rather than from main's last read.
    var viewportOffset: UInt64 {
        controlSurface.interactionState().scrollState.offset
    }
}
