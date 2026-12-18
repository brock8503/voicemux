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
}
