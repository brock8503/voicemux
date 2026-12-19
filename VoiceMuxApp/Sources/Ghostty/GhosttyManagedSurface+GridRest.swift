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

    /// A clear, or a pause's recapture, rewrote the pane's history (`noteHistoryRewritten`), and the follow limit goes
    /// before anything reads the scroll state or a frame is taken. The limit is a row of the old history: the rewrite
    /// leaves it on some row of the new one, where it would stop the viewport partway up as the new rows come, and that
    /// frame would read as output that took a rest in the grid past its top (`rendererShowedFrame`), dropping the rest
    /// for that row: the jump to the reprint's bottom and back where a flick settled over the pipeline dashboard. A
    /// frame at the bottom sets the limit again from the new rows.
    func noteHistoryReplaced() {
        noteHistoryRewritten()
        guard followLimitRow != nil else { return }
        followLimitRow = nil
        _ = controlSurface.setFollowLimit(row: nil)
        VoiceMuxLog.debug(.terminal, "grid.followLimitCleared", ["surface": ghosttyDiagnosticShortID(id)])
    }

    /// Whether the user's scroll rests in the slide's room (`GhosttyPaneGridScroll.slideRestRows`), for the scroll to
    /// bottom button: no row of the terminal's, but off the followed bottom.
    var restsInSlide: Bool {
        scrollState.offset >= scrollState.maxRow && gridScroll.slideRestRows != nil
    }
}
