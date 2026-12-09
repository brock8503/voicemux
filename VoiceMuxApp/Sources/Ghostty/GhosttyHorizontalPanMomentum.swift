import CoreGraphics
import Foundation
import UIKit

/// How a wide terminal's window moves sideways once the finger lifts, as a scroll view's content does: it glides
/// on at the finger's speed, slowing at a scroll view's normal deceleration rate, and a glide that reaches either end
/// runs on past it and springs back. Lifted past an end, it springs straight back. Offsets are the pan's, in points
/// from the canvas's left edge; velocities are in points a second, positive moving the offset up, as a finger moving left does.
struct GhosttyHorizontalPanMomentum: Equatable {
    /// The share of its speed the glide keeps each millisecond (`UIScrollView.DecelerationRate.normal`).
    static let decelerationRate = UIScrollView.DecelerationRate.normal.rawValue
    /// How fast the spring back from past an end settles, per second: critically damped, so it never swings back
    /// past the end, and a fast glide runs past it by about its speed over 14e.
    static let springRate: CGFloat = 14
    /// Below this speed, in points a second, the glide has stopped.
    static let restingSpeed: CGFloat = 8
    /// How close to the end, in points, the spring back has come home.
    static let restingDistance: CGFloat = 0.5
    /// How stiff the rubber band past an end is: a scroll view's 0.55, so a drag past an end moves the window
    /// about half as far at first, and never a whole view's width.
    static let rubberBandStiffness: CGFloat = 0.55

    /// How far the window shows past an end for a finger `overshoot` points past it, in a view `dimension` wide.
    static func rubberBand(_ overshoot: CGFloat, dimension: CGFloat) -> CGFloat {
        guard dimension > 0, overshoot.isFinite else { return 0 }
        let banded = (1 - 1 / (abs(overshoot) * rubberBandStiffness / dimension + 1)) * dimension
        return overshoot < 0 ? -banded : banded
    }

    /// The finger's overshoot for a window shown `banded` points past an end: `rubberBand`'s inverse, so a drag
    /// that catches the window past an end carries on from where it shows.
    static func fingerOvershoot(_ banded: CGFloat, dimension: CGFloat) -> CGFloat {
        guard dimension > 0, banded.isFinite else { return 0 }
        let shown = min(abs(banded), dimension * 0.999)
        let overshoot = shown * dimension / (rubberBandStiffness * (dimension - shown))
        return banded < 0 ? -overshoot : overshoot
    }

    private enum Phase: Equatable {
        /// Slowing from `velocity` at `start`, to `end` seconds in; nil when it rests in range.
        case glide(start: CGFloat, velocity: CGFloat, end: TimeInterval, bounce: Bounce?)
        case spring(Bounce)
    }

    /// A spring back to `edge` that starts `at` seconds in, `displacement` past the edge, moving at `velocity`.
    private struct Bounce: Equatable {
        let edge: CGFloat
        let at: TimeInterval
        let displacement: CGFloat
        let velocity: CGFloat

        func offset(at elapsed: TimeInterval) -> CGFloat {
            let time = CGFloat(max(0, elapsed - at))
            let rate = GhosttyHorizontalPanMomentum.springRate
            let decay = exp(-rate * time)
            return edge + (displacement + (velocity + rate * displacement) * time) * decay
        }

        func velocity(at elapsed: TimeInterval) -> CGFloat {
            let time = CGFloat(max(0, elapsed - at))
            let rate = GhosttyHorizontalPanMomentum.springRate
            let b = velocity + rate * displacement
            return (b - rate * (displacement + b * time)) * exp(-rate * time)
        }

        func isHome(at elapsed: TimeInterval) -> Bool {
            elapsed >= at
                && abs(offset(at: elapsed) - edge) < GhosttyHorizontalPanMomentum.restingDistance
                && abs(velocity(at: elapsed)) < GhosttyHorizontalPanMomentum.restingSpeed
        }
    }

    private let phase: Phase
    private let maxOffset: CGFloat

    /// The motion from `offset`, moving at `velocity`, in a range up to `maxOffset`. A value that isn't finite
    /// counts as resting at the nearest end.
    init(offset: CGFloat, velocity: CGFloat, maxOffset: CGFloat) {
        let maxOffset = maxOffset.isFinite ? max(0, maxOffset) : 0
        self.maxOffset = maxOffset
        let offset = offset.isFinite ? offset : 0
        let velocity = velocity.isFinite ? velocity : 0
        if offset < 0 || offset > maxOffset {
            let edge: CGFloat = offset < 0 ? 0 : maxOffset
            phase = .spring(Bounce(edge: edge, at: 0, displacement: offset - edge, velocity: velocity))
            return
        }
        // The glide's speed falls by the rate each millisecond: v(t) = v e^(kt), x(t) = x + v (e^(kt) - 1) / k.
        let k = Self.k
        let end = abs(velocity) > Self.restingSpeed ? TimeInterval(log(Self.restingSpeed / abs(velocity)) / k) : 0
        let edge: CGFloat = velocity > 0 ? maxOffset : 0
        let reach = offset + velocity * (exp(k * CGFloat(end)) - 1) / k
        var bounce: Bounce?
        if end > 0, velocity > 0 ? reach > maxOffset : reach < 0 {
            // It reaches the end at the time t with e^(kt) = 1 + (edge - x) k / v, at the speed v e^(kt).
            let remaining = 1 + (edge - offset) * k / velocity
            if remaining > 0 {
                let at = TimeInterval(log(remaining) / k)
                bounce = Bounce(edge: edge, at: at, displacement: 0, velocity: velocity * remaining)
            } else {
                bounce = Bounce(edge: edge, at: 0, displacement: 0, velocity: velocity)
            }
        }
        phase = .glide(start: offset, velocity: velocity, end: bounce?.at ?? end, bounce: bounce)
    }

    /// The deceleration per second, from the rate per millisecond: ln(0.998) × 1000, about -2.
    private static var k: CGFloat { CGFloat(log(Double(decelerationRate)) * 1000) }

    /// Where the window is `elapsed` seconds after the finger lifted.
    func offset(at elapsed: TimeInterval) -> CGFloat {
        switch phase {
        case let .spring(bounce):
            return bounce.isHome(at: elapsed) ? bounce.edge : bounce.offset(at: elapsed)
        case let .glide(start, velocity, end, bounce):
            if let bounce, elapsed >= bounce.at {
                return bounce.isHome(at: elapsed) ? bounce.edge : bounce.offset(at: elapsed)
            }
            let time = CGFloat(min(max(0, elapsed), end))
            let offset = start + velocity * (exp(Self.k * time) - 1) / Self.k
            return min(max(offset, 0), maxOffset)
        }
    }

    /// Whether the window has come to rest by `elapsed` seconds.
    func isFinished(at elapsed: TimeInterval) -> Bool {
        switch phase {
        case let .spring(bounce):
            return bounce.isHome(at: elapsed)
        case let .glide(_, _, end, bounce):
            if let bounce { return bounce.isHome(at: elapsed) }
            return elapsed >= end
        }
    }

    /// Where the window comes to rest.
    var restingOffset: CGFloat {
        switch phase {
        case let .spring(bounce):
            return bounce.edge
        case let .glide(start, velocity, end, bounce):
            if let bounce { return bounce.edge }
            let offset = start + velocity * (exp(Self.k * CGFloat(end)) - 1) / Self.k
            return min(max(offset, 0), maxOffset)
        }
    }
}
