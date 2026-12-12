import UIKit

/// Where a held frame taken before a resize shows: the held view over the pane's window, filled with the terminal's
/// background, and the old picture in it at its own size.
struct GhosttyHeldPicturePlacement: Equatable {
    /// The held view's frame in the pane.
    var view: CGRect
    /// The picture's frame in the held view.
    var picture: CGRect
}

/// The held frame's picture, read when the hold took it: the bottom of its last used row (its content's or its
/// cursor's, from its top, in points), whether the pane had history above its screen, and whether it is a
/// full-screen program's screen, which shows from its top.
struct GhosttyHeldPictureRows {
    let frame: CGImage
    let usedBottom: CGFloat?
    let hasHistory: Bool
    let isAlternateScreen: Bool
}

extension GhosttyPaneScrollContainerView {
    /// Whether a held picture `picture` points big was taken at another size than the pane's surface now has: a
    /// rotation or a zoom's frame, taken before tmux's new size reached the surface.
    nonisolated static func isResizedPicture(_ picture: CGSize, viewport: CGSize) -> Bool {
        abs(picture.width - viewport.width) > 0.5 || abs(picture.height - viewport.height) > 0.5
    }

    /// A resize's held picture over the pane's window, `window` big: its last used row's bottom at `rowsBottom`, where
    /// the live surface puts the pane's last row (the window's followed bottom, above the slide's lift), as the reprint
    /// will, so no row moves when the hold lets go. A pane with no history above its screen keeps its first row at
    /// the top instead, as its rows don't reach the bottom. The rest of the window is the terminal's background, not
    /// a cropped picture of the tall grid's history above the rows.
    nonisolated static func resizedHeldPlacement(
        picture: CGSize, usedBottom: CGFloat?, hasHistory: Bool, window: CGSize, rowsBottom: CGFloat
    ) -> GhosttyHeldPicturePlacement {
        let bottom = min(usedBottom.flatMap { $0.isFinite ? $0 : nil } ?? picture.height, picture.height)
        let target = rowsBottom.isFinite ? min(max(rowsBottom, 0), window.height) : window.height
        let top = hasHistory ? target - bottom : min(target - bottom, 0)
        return GhosttyHeldPicturePlacement(
            view: CGRect(origin: .zero, size: window),
            picture: CGRect(origin: CGPoint(x: 0, y: top), size: picture)
        )
    }

    /// Shows the held frame at once, and crossfades it out to the live terminal when the redraw settles; a frame a
    /// held place's search placed is cut away instead, as a crossfade would show two scroll positions at once.
    func synchronizeRedrawSettle() {
        guard let frame = attachedSurface?.redrawSettleFrame else {
            heldPictureRows = nil
            if attachedSurface?.redrawSettleEndsWithCut == true {
                // Only the crossfade: a slide moving the picture with the keyboard goes on.
                redrawSettleImageView.layer.removeAnimation(forKey: "opacity")
                redrawSettleImageView.alpha = 0
                redrawSettleImageView.isHidden = true
                clearHeldPicture()
                return
            }
            guard !redrawSettleImageView.isHidden, redrawSettleImageView.alpha == 1 else { return }
            UIView.animate(
                withDuration: attachedSurface?.redrawSettleReleaseFade ?? GhosttyRedrawSettle.releaseFade,
                delay: 0,
                options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]
            ) {
                self.redrawSettleImageView.alpha = 0
            } completion: { _ in
                guard self.redrawSettleImageView.alpha == 0 else { return }
                self.redrawSettleImageView.isHidden = true
                self.clearHeldPicture()
            }
            return
        }
        if heldPictureRows?.frame !== frame {
            // The frame on screen is the one just taken: its rows are the picture's.
            let rows = currentFrameRows()
            let used = [rows?.contentBottom, rows?.cursorBottom].compactMap { $0 }.filter(\.isFinite).max()
            let scroll = attachedSurface?.scrollState
            heldPictureRows = GhosttyHeldPictureRows(
                frame: frame, usedBottom: used, hasHistory: scroll.map { $0.total > $0.len } ?? false,
                isAlternateScreen: attachedSurface?.isOnAlternateScreen ?? false
            )
            // The held view's place depends on the picture's size (`placeHeldPicture`).
            setNeedsLayout()
        }
        redrawSettleImageView.layer.removeAnimation(forKey: "opacity")
        // A resize's picture placed in the layer draws there: the view's own image would draw it again beneath.
        if !heldPictureLayerShows(frame) {
            redrawSettleImageView.image = UIImage(cgImage: frame, scale: displayScale, orientation: .up)
        }
        redrawSettleImageView.alpha = 1
        redrawSettleImageView.isHidden = false
    }

    /// Empties the held view once it is hidden: its picture, and a resize's picture and background.
    private func clearHeldPicture() {
        redrawSettleImageView.image = nil
        redrawSettleImageView.backgroundColor = .clear
        redrawSettlePictureLayer.contents = nil
    }

    /// Frames the held view: at `held`, the surface's place, for a picture of the surface's own size; for a resize's
    /// (`isResizedPicture`), over the window at `resizedHeldPlacement`.
    func placeHeldPicture(surface: GhosttyManagedSurface, viewportSize: CGSize, lift: CGFloat, held: CGRect) {
        let view = redrawSettleImageView
        guard surface.redrawHoldCause == .resize, let rows = heldPictureRows, surface.redrawSettleFrame === rows.frame,
              case let picture = CGSize(
                  width: CGFloat(rows.frame.width) / displayScale, height: CGFloat(rows.frame.height) / displayScale
              ),
              Self.isResizedPicture(picture, viewport: viewportSize)
        else {
            placeHeldPictureAtSurface(frame: surface.redrawSettleFrame, held: held)
            return
        }
        // The live surface's followed bottom (`GhosttyPaneScrollGeometry.gridTravel`'s target), lifted by the slide.
        let window = scrollWindowHeight
        let follow = coverVisibleHeight > 0 ? min(coverVisibleHeight, window) : window
        // A full-screen program's screen is shown from its top, as the live surface shows it (the program's first
        // frames are drawn at the tall grid's rows, its cursor far below the rows it gets): its top row stays put.
        let alternate = rows.isAlternateScreen
        let placement = Self.resizedHeldPlacement(
            picture: picture, usedBottom: alternate ? 0 : rows.usedBottom,
            hasHistory: alternate ? false : rows.hasHistory,
            window: CGSize(width: viewportSize.width, height: window),
            rowsBottom: follow - (lift.isFinite ? max(lift, 0) : 0)
        )
        view.image = nil
        view.backgroundColor = surface.view.backgroundColor
        if view.frame != placement.view { view.frame = placement.view }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        redrawSettlePictureLayer.contentsScale = displayScale
        redrawSettlePictureLayer.contents = rows.frame
        redrawSettlePictureLayer.frame = placement.picture
        CATransaction.commit()
    }

    /// Frames the held view at `held`, the surface's place, showing `frame`, the hold's picture of the surface's own
    /// size, in place of a resize's picture placed in the layer. With no frame the hold has let go and a resize's
    /// picture is fading out where it is: it stays, placed as it was, until the fade empties it (`clearHeldPicture`),
    /// or a pin during the fade would cut it away at once.
    func placeHeldPictureAtSurface(frame: CGImage?, held: CGRect) {
        let view = redrawSettleImageView
        if redrawSettlePictureLayer.contents != nil {
            guard let frame else { return }
            redrawSettlePictureLayer.contents = nil
            view.backgroundColor = .clear
            view.image = UIImage(cgImage: frame, scale: displayScale, orientation: .up)
        }
        if view.frame != held { view.frame = held }
    }

    /// Whether the held view's picture layer draws `frame`: a resize's picture, placed over the window.
    func heldPictureLayerShows(_ frame: CGImage) -> Bool {
        (redrawSettlePictureLayer.contents as AnyObject?) === frame
    }

    /// The cover changed without moving the surface (its travel frozen under the hold, no slide): a resize's held
    /// picture, placed at the followed bottom the cover sets, goes there again. A rotation's cover settles a moment
    /// after its first layout, which would otherwise leave the picture rows off until the hold let go.
    func placeResizedHeldPictureForCover() {
        guard redrawSettlePictureLayer.contents != nil else { return }
        pinSurfaceToVisibleBounds()
    }

#if DEBUG
    /// For UI tests (`terminal.pane.document`): the held picture's top in the pane (`heldY`, -1 with none held), the
    /// part of the pane its pixels show in (`heldShownTop`, `heldShownBottom`) and the part the held view hides the
    /// live surface in (`heldCoverTop`, `heldCoverBottom`), in points, and whether the picture is a full-screen
    /// program's screen (`heldAlternate`, 1 or 0), which shows from its top.
    var testingHeldDescription: String {
        func points(_ value: CGFloat) -> String { String(format: "%.1f", value) }
        guard attachedSurface?.redrawSettleFrame != nil else { return "heldY=-1" }
        let view = redrawSettleImageView.frame
        let picture: CGRect
        if redrawSettlePictureLayer.contents != nil {
            picture = redrawSettlePictureLayer.frame.offsetBy(dx: view.minX, dy: view.minY)
        } else {
            picture = CGRect(origin: view.origin, size: redrawSettleImageView.image?.size ?? .zero)
        }
        let shown = picture.intersection(view)
        let cover = redrawSettlePictureLayer.contents != nil ? view : shown
        func span(_ name: String, _ rect: CGRect) -> String {
            "\(name)Top=\(points(rect.isNull ? 0 : rect.minY));\(name)Bottom=\(points(rect.isNull ? 0 : rect.maxY))"
        }
        let rows = heldPictureRows.flatMap { $0.frame === attachedSurface?.redrawSettleFrame ? $0 : nil }
        return "heldY=\(points(picture.minY));" + span("heldShown", shown) + ";" + span("heldCover", cover)
            + ";heldAlternate=\(rows?.isAlternateScreen == true ? 1 : 0)"
    }
#endif
}

extension GhosttyPaneGridScroll {
    /// The window stopped being tall (a factor of 1, or a split's pane no taller than the screen): nothing travels or
    /// rests. Under a held frame the travel places the held picture, as `isFrozen` says, so it stays until the hold
    /// ends, and asking for none is remembered for then (`take`): a split's held frame isn't shown from its grid's
    /// top. True when anything changed.
    @discardableResult
    mutating func leaveTallScreen() -> Bool {
        guard !isFrozen else { return take(targetRows: 0) }
        return stopTraveling()
    }
}
