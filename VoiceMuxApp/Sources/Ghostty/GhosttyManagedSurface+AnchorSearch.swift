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

        /// Notes a look at a screen of rows, `away` when it isn't where the search started.
        mutating func look(away: Bool) {
            looked = looked || away
        }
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
        controlSurface.interactionState().scrollState.offset != scrollState.offset
    }
}
