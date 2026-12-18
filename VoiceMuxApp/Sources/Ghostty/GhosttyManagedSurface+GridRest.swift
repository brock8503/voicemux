import Foundation

extension GhosttyManagedSurface {
    /// `resetGridScroll` for a full clear, unless the user rests where nothing keeps the place over the reprint: in the
    /// tall grid's travel with no pin up, where Ghostty's viewport is at its bottom, or in the slide's room after a
    /// flick settles there (`GhosttyPaneGridScroll.slideRestRows`), which is no row of the terminal's. A reset would
    /// drop the rest and move the pane to its bottom under the user. The rest and the travel stay; the user's next
    /// rest or the bottom takes the reprint's rows.
    func resetGridScrollAfterClear() {
        let restsInGrid = gridScroll.restRows != nil && gridScroll.pinLiftRows == nil
        let restsInSlide = gridScroll.restRows == nil && gridScroll.slideRestRows != nil
        guard restsInGrid || restsInSlide else { return resetGridScroll() }
        VoiceMuxLog.debug(.terminal, "grid.resetSkipped", [
            "surface": ghosttyDiagnosticShortID(id),
            "rest": gridScroll.restRows.map(Int.init) ?? -1,
            "slide_rest": gridScroll.slideRestRows.map(Int.init) ?? -1
        ])
    }
}
