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
/// cursor's, from its top, in points), whether the pane had history above its screen, whether it is a full-screen
/// program's screen, which shows from its first row, and how many rows its screen had.
struct GhosttyHeldPictureRows {
    let frame: CGImage
    let usedBottom: CGFloat?
    let hasHistory: Bool
    let isAlternateScreen: Bool
    var screenRows = 0
    /// A full-screen program's screen's last row's bottom, from the picture's top: the last whole row above the
    /// followed bottom the window had at the picture's size. Its content's or cursor's (`usedBottom`) can end rows
    /// above it, as real vim's blank command line does.
    var screenBottom: CGFloat?
}

/// A pane's held picture, while one is held, and the followed bottom its surface had at each of its last few sizes:
/// a resize's picture is taken once the window has turned, its own window's followed bottom gone.
struct GhosttyHeldPicture {
    var rows: GhosttyHeldPictureRows?
    /// Pictures taken so far, one for each frame a hold took: a UI test tells one hold's picture from a later one's.
    var taken = 0
    /// Where the held picture has shown under its hold, to log it moving (`redraw.heldMoved`).
    var moves = GhosttyHeldPictureMoves()
    /// The window the picture is placed over, kept while the screen turns ahead of the pane.
    var window = GhosttyHeldPictureWindowKeeper()
    /// From the surface's top, newest last.
    private(set) var followedBottoms: [(size: CGSize, bottom: CGFloat)] = []

    /// Notes the followed bottom, from the surface's top, of a surface `size` big.
    mutating func remember(followedBottom bottom: CGFloat, surfaceSize size: CGSize) {
        guard bottom.isFinite else { return }
        if let last = followedBottoms.last, last.size == size, last.bottom == bottom { return }
        followedBottoms.removeAll { $0.size == size }
        followedBottoms.append((size, bottom))
        if followedBottoms.count > 4 { followedBottoms.removeFirst() }
    }

    /// The followed bottom last noted for a surface `size` big (within half a point), if any.
    func followedBottom(surfaceSize size: CGSize) -> CGFloat? {
        followedBottoms.last { abs($0.size.width - size.width) <= 0.5 && abs($0.size.height - size.height) <= 0.5 }?
            .bottom
    }
}

/// A full-screen program's rows in a surface: where its last row ends, from the surface's top (or the point they
/// end at or above, rounded down to a whole row, for the live surface's followed bottom), and how many there are.
struct GhosttyScreenRows: Equatable {
    var bottom: CGFloat?
    var count: Int
}

extension GhosttyPaneScrollContainerView {
    var heldPictureRows: GhosttyHeldPictureRows? {
        get { heldPicture.rows }
        set { heldPicture.rows = newValue }
    }

    /// Where a full-screen program's screen ends under `followed`: at its last whole row above it, as the live
    /// surface's does (`alternateHeldPlacement`).
    nonisolated static func screenRowsBottom(followed: CGFloat?, cellHeight: CGFloat) -> CGFloat? {
        guard let followed, followed.isFinite, cellHeight.isFinite, cellHeight > 0 else { return nil }
        return (followed / cellHeight + GhosttyPaneScrollGeometry.slideRowTolerance).rounded(.down) * cellHeight
    }

    /// Where a held picture's full-screen screen ends (`screenRowsBottom`), at most a row below the rows it uses: a
    /// bottom noted while the window turned, or while the pane was drawn at a scale, can be the window's, rows below
    /// the program's own (a turn back upright before landscape's reprint settled noted the window's 23 rows for a
    /// 6-row screen). Its last row can be a blank one, as real vim's command line is, but no more than one.
    nonisolated static func heldScreenRowsBottom(
        followed: CGFloat?, usedBottom: CGFloat?, cellHeight: CGFloat
    ) -> CGFloat? {
        guard let noted = screenRowsBottom(followed: followed, cellHeight: cellHeight) else { return nil }
        guard let usedBottom, usedBottom.isFinite,
              let usedRows = screenRowsBottom(followed: usedBottom + cellHeight, cellHeight: cellHeight)
        else { return noted }
        return min(noted, usedRows)
    }

    /// Where a held picture's full-screen screen ends. A frame drawn at the surface's size has its rows `topRows`
    /// rows down (those drawn under the top bars, set with that size), so its `screenRows` rows end there whatever
    /// its last row holds, blank or not. Another frame (nil `topRows`) goes by the followed bottom noted for its size
    /// (`heldScreenRowsBottom`), which a turn can note at the window's.
    nonisolated static func heldPictureScreenBottom(
        topRows: UInt16?, screenRows: Int, followed: CGFloat?, usedBottom: CGFloat?, cellHeight: CGFloat
    ) -> CGFloat? {
        guard let topRows, screenRows > 0, cellHeight.isFinite, cellHeight > 0 else {
            return heldScreenRowsBottom(followed: followed, usedBottom: usedBottom, cellHeight: cellHeight)
        }
        return CGFloat(Int(topRows) + screenRows) * cellHeight
    }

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

    /// A full-screen program's held picture through a resize, over the pane's window, `window` big: its first row
    /// where the reprint's first row will be. A program's rows end at the last whole row above the followed bottom
    /// (`live.bottom`) of a surface taller than they are, the band above them under the top bar, in the picture as on
    /// the live surface, so its first row is `rows.count` up from its `rows.bottom`, and the reprint's `live.count`
    /// up from there. Before tmux's new size reaches the surface its rows are the picture's, which then end there.
    /// With no rows or cell height to place by, or a picture as wide as the window and at least as tall (a
    /// program's entry, no turn), the picture shows from the window's top. One as wide but shorter was taken with
    /// the keyboard's cover at another height, as a turn back's held picture from before the turn is: by the top,
    /// its rows showed 3 rows above the reprint's through the fade (M4 video, 2026-12-17).
    nonisolated static func alternateHeldPlacement(
        picture: CGSize, rows: GhosttyScreenRows, window: CGSize, live: GhosttyScreenRows, cellHeight: CGFloat
    ) -> GhosttyHeldPicturePlacement {
        let view = CGRect(origin: .zero, size: window)
        // A program's entry at the pane's own width holds its first frames, drawn at the tall grid's rows from its
        // top, the cursor far below: they show from the top. Any other picture is placed by its rows.
        guard abs(picture.width - window.width) > 0.5 || picture.height < window.height - 0.5,
              rows.count > 0, live.count > 0, cellHeight.isFinite, cellHeight > 0,
              let bottom = rows.bottom.flatMap({ $0.isFinite ? min($0, picture.height) : nil })
        else { return GhosttyHeldPicturePlacement(view: view, picture: CGRect(origin: .zero, size: picture)) }
        let followed = live.bottom.flatMap { $0.isFinite ? min(max($0, 0), window.height) : nil } ?? window.height
        let target = (followed / cellHeight + GhosttyPaneScrollGeometry.slideRowTolerance).rounded(.down) * cellHeight
        let liveFirstRow = target - CGFloat(live.count) * cellHeight
        let pictureFirstRow = bottom - CGFloat(rows.count) * cellHeight
        return GhosttyHeldPicturePlacement(
            view: view, picture: CGRect(origin: CGPoint(x: 0, y: liveFirstRow - pictureFirstRow), size: picture)
        )
    }

    /// Shows the held frame at once, and crossfades it out to the live terminal when the redraw settles; a frame a
    /// held place's search placed is cut away instead, as a crossfade would show two scroll positions at once.
    func synchronizeRedrawSettle() {
        guard let frame = attachedSurface?.redrawSettleFrame else {
            // A full-screen program's picture keeps its rows through the fade (`placeHeldPicture`).
            if heldPictureRows.map({ !($0.isAlternateScreen && heldPictureLayerShows($0.frame)) }) ?? true {
                heldPictureRows = nil
            }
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
            heldPicture.taken += 1
            // The frame on screen is the one just taken: its rows are the picture's.
            let rows = currentFrameRows()
            let used = [rows?.contentBottom, rows?.cursorBottom].compactMap { $0 }.filter(\.isFinite).max()
            let scroll = attachedSurface?.scrollState
            heldPictureRows = GhosttyHeldPictureRows(
                frame: frame, usedBottom: used, hasHistory: scroll.map { $0.total > $0.len } ?? false,
                isAlternateScreen: attachedSurface?.isOnAlternateScreen ?? false, screenRows: Int(scroll?.len ?? 0)
            )
            // A full-screen program's screen ends where the surface drew its rows (`heldPictureScreenBottom`).
            if let surface = attachedSurface, surface.isOnAlternateScreen {
                heldPictureRows?.screenBottom = screenBottom(of: frame, surface: surface, usedBottom: used)
            }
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

    /// Where `frame`'s full-screen screen ends in it (`heldPictureScreenBottom`), at `surface`'s rows now.
    private func screenBottom(of frame: CGImage, surface: GhosttyManagedSurface, usedBottom: CGFloat?) -> CGFloat? {
        let scale = displayScale
        let size = CGSize(width: CGFloat(frame.width) / scale, height: CGFloat(frame.height) / scale)
        let drawnAtSurfaceSize = !Self.isResizedPicture(size, viewport: surface.view.bounds.size)
        return Self.heldPictureScreenBottom(
            topRows: drawnAtSurfaceSize ? surface.controlSurface.topOverscanRows : nil,
            screenRows: Int(surface.scrollState.len), followed: heldPicture.followedBottom(surfaceSize: size),
            usedBottom: usedBottom, cellHeight: cellHeight(for: surface)
        )
    }

    /// Empties the held view once it is hidden: its picture, and a resize's picture and background.
    private func clearHeldPicture() {
        redrawSettleImageView.image = nil
        redrawSettleImageView.backgroundColor = .clear
        redrawSettlePictureLayer.contents = nil
        heldPictureRows = nil
    }

    /// Frames the held view: at `held`, the surface's place, for a picture of the surface's own size; for a resize's
    /// (`isResizedPicture`), over the window at `resizedHeldPlacement`.
    func placeHeldPicture(surface: GhosttyManagedSurface, viewportSize: CGSize, lift: CGFloat, held: CGRect) {
        let view = redrawSettleImageView, window = heldPictureWindow()
        // In the surface, so the same bottom however far the slide lifts it. Not for a surface taller than the window:
        // a program's first frames on the tall grid are drawn from its top, wherever the followed bottom is.
        if viewportSize.height <= scrollWindowHeight + 0.5 {
            heldPicture.remember(followedBottom: followedBottom + surfaceRise, surfaceSize: viewportSize)
        }
        // A full-screen program's picture fading out follows the reprint's rows: the reprint that ended the hold can
        // come with tmux's last size, a row from the one the picture was placed by.
        if surface.redrawSettleFrame == nil, let rows = heldPictureRows, rows.isAlternateScreen,
           heldPictureLayerShows(rows.frame) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let placement = alternatePlacement(rows, surface: surface, viewport: viewportSize, lift: lift)
            redrawSettlePictureLayer.frame = placement.picture
            CATransaction.commit()
            return
        }
        guard surface.redrawHoldCause == .resize, let rows = heldPictureRows, surface.redrawSettleFrame === rows.frame,
              case let picture = CGSize(
                  width: CGFloat(rows.frame.width) / displayScale, height: CGFloat(rows.frame.height) / displayScale
              ),
              Self.isResizedPicture(picture, viewport: viewportSize)
        else {
            placeHeldPictureAtSurface(frame: surface.redrawSettleFrame, held: held)
            return
        }
        // A full-screen program's screen shows from its first row, where the reprint's will be (its cursor, far
        // below the rows a first frame drawn at the old size gets, doesn't place it).
        let placement = rows.isAlternateScreen
            ? alternatePlacement(rows, surface: surface, viewport: viewportSize, lift: lift)
            : Self.resizedHeldPlacement(
                picture: picture, usedBottom: rows.usedBottom, hasHistory: rows.hasHistory,
                window: CGSize(width: viewportSize.width, height: window.height),
                rowsBottom: heldRowsBottom(lift: lift)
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

    /// The live surface's followed bottom (`GhosttyPaneScrollGeometry.gridTravel`'s target), lifted by the slide.
    private func heldRowsBottom(lift: CGFloat) -> CGFloat {
        heldPictureWindow().followedBottom - (lift.isFinite ? max(lift, 0) : 0)
    }

    /// The bottom of the part of the window the pane's rows end above: the cover's top, or the window's bottom.
    var followedBottom: CGFloat {
        let window = scrollWindowHeight
        return coverVisibleHeight > 0 ? min(coverVisibleHeight, window) : window
    }

    /// Where the live surface's full-screen program's rows end, for its held picture to go by: at the window's
    /// `followed` bottom, or above it where the pane cuts them off (`alternateFloor`), as a turn with the keyboard up
    /// gives the program only the rows above the toolbar's keys.
    nonisolated static func heldLiveRowsBottom(followed: CGFloat, alternateFloor: CGFloat?) -> CGFloat {
        guard let alternateFloor, alternateFloor.isFinite else { return followed }
        return min(followed, alternateFloor)
    }

    /// Where a full-screen program's held picture `rows` goes over the window (`alternateHeldPlacement`).
    private func alternatePlacement(
        _ rows: GhosttyHeldPictureRows, surface: GhosttyManagedSurface, viewport: CGSize, lift: CGFloat
    ) -> GhosttyHeldPicturePlacement {
        let scale = displayScale
        return Self.alternateHeldPlacement(
            picture: CGSize(width: CGFloat(rows.frame.width) / scale, height: CGFloat(rows.frame.height) / scale),
            rows: GhosttyScreenRows(bottom: rows.screenBottom ?? rows.usedBottom, count: rows.screenRows),
            window: CGSize(width: viewport.width, height: heldPictureWindow().height),
            live: GhosttyScreenRows(
                bottom: Self.heldLiveRowsBottom(
                    followed: heldRowsBottom(lift: lift), alternateFloor: alternateScreenFloor(for: surface)
                ),
                count: Int(surface.scrollState.len)
            ),
            cellHeight: cellHeight(for: surface)
        )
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
    /// program's screen (`heldAlternate`, 1 or 0), which shows from its top, and which picture the pane has held
    /// (`heldPicture`), counted from its first, also with nothing held; and why the frame is held (`heldCause`, as
    /// `testingCauseNumber` numbers it).
    var testingHeldDescription: String {
        func points(_ value: CGFloat) -> String { String(format: "%.1f", value) }
        guard attachedSurface?.redrawSettleFrame != nil else { return "heldY=-1;heldPicture=\(heldPicture.taken)" }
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
            + ";heldAlternate=\(rows?.isAlternateScreen == true ? 1 : 0);heldPicture=\(heldPicture.taken)"
            + ";heldCause=\(attachedSurface?.redrawHoldCause.map(Self.testingCauseNumber) ?? 0)"
    }

    /// A hold's cause as a number a UI test reads with the rest: 1 resize, 2 pane switch, 3 anchor search, 4 clear;
    /// 0 is none.
    static func testingCauseNumber(_ cause: GhosttyRedrawSettle.Cause) -> Int {
        switch cause {
        case .resize: 1
        case .paneSwitch: 2
        case .anchorSearch: 3
        case .clear: 4
        }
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
