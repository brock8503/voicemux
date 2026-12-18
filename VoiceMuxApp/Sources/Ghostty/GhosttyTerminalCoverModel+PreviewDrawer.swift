import CoreGraphics

extension GhosttyTerminalCoverModel {
    /// How far the preview drawer reaches up from the screen's bottom edge: from `drawerTop`, its sheet's top edge,
    /// down to `screenBottom`, both in the window's points. 0 with no drawer up, or one off the screen.
    static func drawerOverlap(drawerTop: CGFloat?, screenBottom: CGFloat) -> CGFloat {
        guard let drawerTop, drawerTop.isFinite, screenBottom.isFinite else { return 0 }
        return max(0, screenBottom - drawerTop)
    }

    /// The cover the panes slide above (`GhosttyPaneScrollGeometry.slide`): the keyboard's and the composer's
    /// (`coverHeight`), or the preview drawer's at its partial height where that reaches higher, less what the
    /// terminal leaves below itself. The higher of the two, never their sum: the drawer rises over the keyboard.
    /// A full-screen program's rows (`programCover`) don't count the drawer, so a preview sends tmux nothing.
    func paneSlideCover(drawerOverlap: CGFloat) -> CGFloat {
        guard drawerOverlap.isFinite, drawerOverlap > 0 else { return coverHeight }
        return max(coverHeight, drawerOverlap - terminalBottomInset)
    }
}
