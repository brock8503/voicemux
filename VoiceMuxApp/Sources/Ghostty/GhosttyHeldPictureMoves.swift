import UIKit

/// Where a held frame's picture has shown in the pane while its hold is up: a picture that moves under a hold shows
/// the pane's rows shifted until the hold lets go. Each move is logged as `redraw.heldMoved`, a few per hold.
struct GhosttyHeldPictureMoves {
    /// The most moves one held frame logs, so a slide moving the picture with the keyboard can't flood the log.
    static let perHoldLimit = 8

    private var frame: CGImage?
    private var top: CGFloat?
    private var logged = 0

    /// Notes the held picture's top in the pane, `nil` with no frame held, and returns how far it moved, in points,
    /// since the same frame was last noted: half a point or more, and only within `perHoldLimit` moves of a hold.
    mutating func note(frame: CGImage?, top: CGFloat) -> CGFloat? {
        guard let frame, top.isFinite else {
            self = Self()
            return nil
        }
        guard self.frame === frame, let last = self.top else {
            self = Self()
            self.frame = frame
            self.top = top
            return nil
        }
        self.top = top
        let moved = top - last
        guard abs(moved) >= 0.5, logged < Self.perHoldLimit else { return nil }
        logged += 1
        return moved
    }

    /// What a move is logged with: the hold's cause, the live surface's rise above the window's top, the slide's
    /// lift and the cell height, in points, and the surface's short id.
    struct Context {
        var cause: GhosttyRedrawSettle.Cause?
        var rise: CGFloat
        var lift: CGFloat
        var cellHeight: CGFloat
        var surface: String
    }

    /// Notes the held picture's top, and logs `redraw.heldMoved` when it moved: by `dy` points (down is positive),
    /// as `rows` rows, with the hold's cause, the live surface's rise and the slide's lift.
    mutating func noteAndLog(frame: CGImage?, top: CGFloat, _ context: Context) {
        guard let moved = note(frame: frame, top: top) else { return }
        let cell = context.cellHeight
        VoiceMuxLog.info(.terminal, "redraw.heldMoved", [
            "surface": context.surface,
            "cause": context.cause?.rawValue ?? "none",
            "dy": String(format: "%.1f", moved),
            "rows": String(format: "%.1f", cell > 0 && cell.isFinite ? moved / cell : 0),
            "rise": String(format: "%.1f", context.rise),
            "lift": String(format: "%.1f", context.lift.isFinite ? context.lift : 0)
        ])
    }
}

extension GhosttyPaneScrollContainerView {
    /// The held picture's top in the pane: the held view's, plus a resize's picture's place in it.
    var heldPictureTop: CGFloat {
        let view = redrawSettleImageView.frame
        guard redrawSettlePictureLayer.contents != nil else { return view.minY }
        return view.minY + redrawSettlePictureLayer.frame.minY
    }

    /// Logs the held picture moving under its hold (`GhosttyHeldPictureMoves`), once it has been placed.
    func noteHeldPictureMove(surface: GhosttyManagedSurface, lift: CGFloat) {
        heldPicture.moves.noteAndLog(frame: surface.redrawSettleFrame, top: heldPictureTop, .init(
            cause: surface.redrawHoldCause, rise: surfaceRise, lift: lift, cellHeight: cellHeight(for: surface),
            surface: ghosttyDiagnosticShortID(surface.id)
        ))
    }
}
