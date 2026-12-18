import Foundation

extension GhosttyManagedSurface {
    /// `resetGridScroll` for a full clear, unless the user rests in the tall grid's travel with no pin up: Ghostty's
    /// viewport is at its bottom there, so nothing keeps that place over the reprint, and a reset would drop the rest
    /// and move the pane to its bottom under the user. The rest and the travel stay; the user's next rest or the
    /// bottom takes the reprint's rows.
    func resetGridScrollAfterClear() {
        guard gridScroll.restRows != nil, gridScroll.pinLiftRows == nil else { return resetGridScroll() }
        VoiceMuxLog.debug(.terminal, "grid.resetSkipped", [
            "surface": ghosttyDiagnosticShortID(id), "rest": gridScroll.restRows.map(Int.init) ?? -1
        ])
    }
}
