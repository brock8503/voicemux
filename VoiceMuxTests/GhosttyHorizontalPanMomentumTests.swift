@testable import VoiceMux
import XCTest

final class GhosttyHorizontalPanMomentumTests: XCTestCase {
    private typealias Momentum = GhosttyHorizontalPanMomentum

    /// The offsets every 1/60 s until the motion rests, at most 5 s.
    private func frames(_ motion: Momentum) -> [CGFloat] {
        var offsets: [CGFloat] = []
        var time: TimeInterval = 0
        while time <= 5 {
            offsets.append(motion.offset(at: time))
            if motion.isFinished(at: time) { break }
            time += 1.0 / 60
        }
        return offsets
    }

    /// A flick glides on after the finger lifts, slowing each frame, and rests where a scroll view's content would:
    /// at the normal rate, about half its speed in points further on.
    func testAFlickGlidesOnAndSlowsLikeAScrollView() {
        let motion = Momentum(offset: 100, velocity: 1000, maxOffset: 2000)
        let offsets = frames(motion)
        XCTAssertEqual(offsets.first, 100)
        let steps = zip(offsets.dropFirst(), offsets).map { $0 - $1 }
        XCTAssertTrue(steps.allSatisfy { $0 >= 0 }, "the glide went back")
        XCTAssertTrue(zip(steps.dropFirst(), steps).allSatisfy { $0 <= $1 + 0.001 }, "the glide sped up")
        XCTAssertEqual(steps.first ?? 0, 1000.0 / 60, accuracy: 1, "the glide didn't start at the finger's speed")
        // A scroll view's projection: v / 1000 × rate / (1 − rate), less the tail under the resting speed.
        XCTAssertEqual(motion.restingOffset, 100 + 499, accuracy: 6)
        XCTAssertEqual(offsets.last ?? 0, motion.restingOffset, accuracy: 0.001)
        XCTAssertTrue(motion.isFinished(at: 5))
    }

    /// A flick the other way glides the offset down, and a slow lift doesn't glide at all.
    func testAFlickLeftGlidesBackAndASlowLiftRests() {
        let back = Momentum(offset: 900, velocity: -600, maxOffset: 2000)
        XCTAssertLessThan(back.restingOffset, 900 - 250)
        let still = Momentum(offset: 900, velocity: 4, maxOffset: 2000)
        XCTAssertTrue(still.isFinished(at: 0))
        XCTAssertEqual(still.restingOffset, 900)
    }

    /// A glide that reaches an end runs on past it by a little and springs back to it, never swinging past it the
    /// other way, and rests at the end.
    func testAGlideThatReachesAnEndBouncesBackToIt() {
        let motion = Momentum(offset: 250, velocity: 2000, maxOffset: 300)
        let offsets = frames(motion)
        let farthest = offsets.max() ?? 0
        XCTAssertGreaterThan(farthest, 300, "the glide stopped dead at the end")
        XCTAssertLessThan(farthest, 300 + 80, "the glide ran too far past the end")
        let peak = offsets.firstIndex(of: farthest) ?? 0
        XCTAssertTrue(offsets[peak...].allSatisfy { $0 >= 300 }, "the spring back swung past the end")
        XCTAssertEqual(offsets.last, 300)
        XCTAssertEqual(motion.restingOffset, 300)
        XCTAssertLessThan(Double(offsets.count) / 60, 1.5, "the bounce took too long to settle")
    }

    /// Lifted past an end, the window springs straight back to it, and rests there.
    func testLiftedPastAnEndItSpringsBack() {
        let motion = Momentum(offset: -40, velocity: 0, maxOffset: 300)
        let offsets = frames(motion)
        XCTAssertEqual(offsets.first, -40)
        XCTAssertTrue(offsets.allSatisfy { $0 <= 0 }, "the spring back swung past the end")
        XCTAssertEqual(offsets.last, 0)
        let right = Momentum(offset: 340, velocity: 0, maxOffset: 300)
        XCTAssertEqual(right.restingOffset, 300)
        XCTAssertEqual(frames(right).last, 300)
    }

    /// Past an end the window moves less than the finger, by a scroll view's rubber band: about half at first,
    /// never as far as the view's width, and the finger's overshoot comes back from what shows.
    func testTheRubberBandPastAnEnd() {
        let small = Momentum.rubberBand(10, dimension: 400)
        XCTAssertEqual(small, 10 * 0.55, accuracy: 0.2)
        XCTAssertLessThan(Momentum.rubberBand(10_000, dimension: 400), 400)
        XCTAssertEqual(Momentum.rubberBand(-60, dimension: 400), -Momentum.rubberBand(60, dimension: 400))
        for overshoot: CGFloat in [-150, -20, 0, 35, 300] {
            let banded = Momentum.rubberBand(overshoot, dimension: 400)
            XCTAssertEqual(Momentum.fingerOvershoot(banded, dimension: 400), overshoot, accuracy: 0.01)
        }
        XCTAssertEqual(Momentum.rubberBand(.nan, dimension: 400), 0)
        XCTAssertEqual(Momentum.rubberBand(30, dimension: 0), 0)
    }

    /// A value that isn't a number rests at the nearest end.
    func testNonFiniteValuesRest() {
        let motion = Momentum(offset: .nan, velocity: .infinity, maxOffset: 300)
        XCTAssertTrue(motion.isFinished(at: 0))
        XCTAssertEqual(motion.restingOffset, 0)
    }
}
