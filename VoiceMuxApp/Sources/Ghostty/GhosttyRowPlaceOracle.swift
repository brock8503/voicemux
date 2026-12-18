#if DEBUG
/// Checks WHERE each frame on screen drew its rows, from their marks (`GhosttyRowMarks`) read from its pixels, against
/// where the finger put them. `GhosttyRowMarkOracle` passes a frame drawn whole at the wrong place; this one fails it.
/// It knows nothing of how the place is kept (Ghostty's viewport, an anchor, a held picture): a held picture is read
/// from the same pixels as any frame.
///
/// A frame's place is the row at the top of the strip the probe reads, with the part of it scrolled past: from the
/// second mark down (the first may be cut) and the marks' spacing. Marks repeat every `GhosttyRowMarks.rows` rows, so
/// a place and every move are known modulo that: a jump of exactly that many rows reads as none.
///
/// A slow simulator draws the finger's move and the scroll position a frame late (a frame there is 60 to 130 ms), so
/// a step counts the finger's travel over the last two frames, a coast goes by the faster of its last two speeds, and a
/// frame that follows a finger seen in the last two frames, or a scroll that began there, may move as far as the
/// scroll position did over them.
///
/// It records each way the picture left the finger, at rest, coasting and in a drift only by a move the user sees
/// (`jumpRows` or more):
/// - `step`: with a finger down, the picture moved more than the finger did (plus a row; nothing with the finger
///   still); coasting or settling, more than twice its speed plus a row;
/// - `drift`: with a finger down, the row under the finger is no longer the one it took hold of (the touch's first
///   frame that made no step, taken again after each step): a wrong landing, or a picture the finger no longer moves
///   (a stuck hold);
/// - `bottom`: the frame shows the pane's followed bottom while the scroll position is rows above it, or the scroll
///   position itself went to the end from rows above it with no finger down, at rest or as a coast stopped (a coast
///   that reaches the end slows onto it, or is still moving there); a picture that follows it there matches it, and
///   the user's place is still lost;
/// - `rest`: the picture moved with no finger down and nothing coasting;
/// - `coast`: the first frame of a new repaint (a tick) stopped or turned back a coast that was moving.
struct GhosttyRowPlaceOracle: Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case step, drift, bottom, rest, coast
    }

    /// What the finger is doing at a frame.
    enum State: String, Sendable {
        /// A finger is down and moved in the last `lag` seconds.
        case drag
        /// A finger is down and has not moved in that time.
        case still
        /// No finger: a coast, or the moment a scroll begins or settles.
        case coast
        /// No finger and nothing coasting, after a coast the finger let go of: where a flick settles.
        case settled
        case rest
    }

    /// One frame on screen.
    struct Frame: Sendable {
        var time: Double
        /// The place, the repaint that drew it and the rows' height in points; nil when too few marks were read.
        var picture: Picture?
        /// The finger's height on the pane in points while a scroll's touch is down.
        var fingerY: Double?
        /// A finger on the pane or a coast (`GhosttyScrollFrame.touching`, `decelerating`).
        var moving: Bool
        /// How far the scroll position is above its end, in points.
        var aboveBottom: Double?
    }

    struct Picture: Equatable, Sendable {
        var place: Double
        var repaint: Int
        var rowHeight: Double
    }

    struct Violation: Equatable, Sendable {
        var kind: Kind
        var time: Double
        var state: State
        var detail: String
    }

    /// A frame shows a finger's move a frame or two late: its travel counts from this long before the last frame.
    static let lag = 0.1
    /// What a place read from whole pixels may differ by with nothing moved, in rows.
    static let stillSlack = 0.25
    /// After the last frame of a scroll, the picture may still settle on a whole row for this long.
    static let settle = 0.3
    /// A coast slower than this, in rows a second, may stop at any frame.
    static let coastingSpeed = 20.0
    /// The scroll position must be this many rows above its end for a frame at the bottom to be wrong.
    static let bottomRows = 3.0
    /// A move at rest, a coast's step past its speed or a drift fails from this many rows: less is a frame late.
    static let jumpRows = 3.0
    /// The most violations of each kind the report lists, so a run of one kind can't hide another; the counts go on.
    static let listed = 10

    private(set) var frames = 0
    private(set) var readFrames = 0
    private(set) var stateFrames: [State: Int] = [:]
    /// Repaints that arrived in each state: under a finger down and still is where the phone's jumps came in.
    private(set) var ticks: [State: Int] = [:]
    var stillTicks: Int { ticks[.still] ?? 0 }
    /// Frames in each state with any violation.
    private(set) var wrongFrames: [State: Int] = [:]
    private(set) var counts: [Kind: Int] = [:]
    private(set) var violations: [Violation] = []

    private var bottomPlace: Double?
    private var rowHeight = 14.0
    private var fingers: [(time: Double, rows: Double?)] = []
    private var anchor: Double?
    private var lastScrollAt = -Double.infinity
    private var lastRepaint: Int?
    private var previous: Last?
    /// The frame read last, kept as `previous` is replaced, and the one read before it.
    private var earlier: Last?
    private var before: Last?
    /// The last three frames, read or not.
    private var recent: [Recent] = []
    /// The last scroll ended in a coast with no finger down.
    private var coasted = false
    private var wrongAt: Double?

    /// The frame read before this one, and how fast its picture was moving, in rows a second.
    private struct Last: Sendable {
        var time: Double
        var picture: Picture
        var hadFinger: Bool
        var speed: Double
    }

    /// A frame's scroll position in rows above its end, whether a finger was down and whether it was `moving`.
    private struct Recent: Sendable {
        var above: Double?
        var finger: Bool
        var moving: Bool
    }

    /// `value` as the nearest move it can be, the marks repeating every `GhosttyRowMarks.rows` rows.
    static func wrapped(_ value: Double) -> Double {
        let period = Double(GhosttyRowMarks.rows)
        let turned = (value + period / 2).truncatingRemainder(dividingBy: period)
        return (turned < 0 ? turned + period : turned) - period / 2
    }

    /// The place `bands` show (`GhosttyRowMarkOracle.bands`), or nil with fewer than three marks.
    static func picture(of bands: [GhosttyRowMarkOracle.Band]) -> Picture? {
        var marks: [(top: Int, code: Int)] = []
        for band in bands {
            // A row read in two parts, a pixel row of something else between them, is one mark.
            if case let .code(code) = band.reading, marks.last?.code != code { marks.append((band.top, code)) }
        }
        guard marks.count >= 3, let last = marks.last else { return nil }
        let height = Double(last.top - marks[1].top) / Double(marks.count - 2)
        guard height >= 4 else { return nil }
        let place = Double(GhosttyRowMarks.row(of: marks[1].code)) - Double(marks[1].top) / height
        let period = Double(GhosttyRowMarks.rows)
        return Picture(
            place: (place.truncatingRemainder(dividingBy: period) + period).truncatingRemainder(dividingBy: period),
            repaint: GhosttyRowMarks.repaint(of: marks[1].code), rowHeight: height
        )
    }

    /// A frame from before the user's first scroll: the pane at its followed bottom, whose place `bottom` goes by.
    mutating func noteBottom(_ picture: Picture?) {
        guard let picture else { return }
        bottomPlace = picture.place
        rowHeight = picture.rowHeight
    }

    mutating func observe(_ frame: Frame) {
        frames += 1
        rowHeight = frame.picture?.rowHeight ?? rowHeight
        let finger = frame.fingerY.map { $0 / rowHeight }
        fingers.append((frame.time, finger))
        fingers.removeAll { $0.time < frame.time - 1 }
        let scrolledAt = lastScrollAt
        if frame.moving || finger != nil { lastScrollAt = frame.time }
        let seen = Recent(above: frame.aboveBottom.map { $0 / rowHeight }, finger: finger != nil, moving: frame.moving)
        recent = Array((recent + [seen]).suffix(3))
        if finger != nil { coasted = false } else if frame.moving { coasted = true }
        guard let picture = frame.picture else { return }
        readFrames += 1
        if finger == nil { anchor = nil }
        let last = previous
        let moved = last.map { Self.wrapped(picture.place - $0.picture.place) } ?? 0
        let speed = last.map { moved / max(frame.time - $0.time, 0.001) } ?? 0
        before = earlier
        earlier = previous
        previous = Last(time: frame.time, picture: picture, hadFinger: finger != nil, speed: speed)
        guard let last else { return }
        let state: State
        if let finger, last.hadFinger {
            let since = min(last.time - Self.lag, before?.time ?? last.time)
            state = touch(frame, picture, finger: finger, moved: moved, since: since)
        } else if finger != nil || last.hadFinger || frame.moving || frame.time - scrolledAt < Self.settle {
            state = .coast
            coast(frame, picture, moved: moved, speed: speed, last: last)
        } else {
            state = coasted ? .settled : .rest
            if abs(moved) >= Self.jumpRows {
                fail(.rest, frame.time, state, String(format: "moved %.2f rows to row %.2f", moved, picture.place))
            }
        }
        stateFrames[state, default: 0] += 1
        if let lastRepaint, lastRepaint != picture.repaint { ticks[state, default: 0] += 1 }
        lastRepaint = picture.repaint
        checkBottom(frame, picture, state)
    }

    /// A finger down at this frame and the one before: the picture moves as the finger did, and no more.
    private mutating func touch(
        _ frame: Frame, _ picture: Picture, finger: Double, moved: Double, since: Double
    ) -> State {
        let recent = fingers.filter { $0.time >= since }.compactMap(\.rows)
        let travel = zip(recent, recent.dropFirst()).reduce(0) { $0 + abs($1.1 - $1.0) }
        let state: State = travel < 0.1 ? .still : .drag
        let allowed = travel + (state == .still ? Self.stillSlack : 1)
        let stepped = abs(moved) > allowed
        if stepped {
            fail(.step, frame.time, state, String(
                format: "moved %.2f rows to row %.2f, the finger %.2f, so at most %.2f",
                moved, picture.place, travel, allowed
            ))
            // The step fails on its own; a picture it took off, or brought back, is no row the finger held.
            anchor = nil
        }
        // The finger going down the pane takes the rows down with it: the row at the top is an earlier one.
        let held = picture.place + finger
        guard let anchor else {
            if !stepped { self.anchor = held }
            return state
        }
        let drift = Self.wrapped(held - anchor)
        if abs(drift) >= travel + Self.jumpRows {
            fail(.drift, frame.time, state, String(
                format: "row %.2f is %.2f rows from the row the finger holds", picture.place, drift
            ))
        }
        return state
    }

    /// No finger: the picture's speed changes smoothly, and a tick doesn't stop a coast that was moving.
    private mutating func coast(
        _ frame: Frame, _ picture: Picture, moved: Double, speed: Double, last: Last
    ) {
        var allowed = 2 * max(abs(last.speed), abs(before?.speed ?? 0)) * (frame.time - last.time) + 1
        let fingerSeen = recent.dropLast().contains { $0.finger }
        let began = zip(recent, recent.dropFirst()).contains { !$0.0.moving && $0.1.moving }
        if fingerSeen || began, let first = recent.first?.above, let now = recent.last?.above {
            allowed = max(allowed, abs(now - first) + 1)
        }
        if abs(moved) > allowed, abs(moved) >= Self.jumpRows {
            fail(.step, frame.time, .coast, String(
                format: "moved %.2f rows to row %.2f, at most %.2f at its speed", moved, picture.place, allowed
            ))
        }
        guard picture.repaint != last.picture.repaint, !last.hadFinger, frame.fingerY == nil,
              abs(last.speed) >= Self.coastingSpeed, speed * last.speed <= 0 || abs(speed) < abs(last.speed) / 4
        else { return }
        fail(.coast, frame.time, .coast, String(
            format: "a tick took the coast from %.1f to %.1f rows a second", last.speed, speed
        ))
    }

    private mutating func checkBottom(_ frame: Frame, _ picture: Picture, _ state: State) {
        if recent.count >= 2, let from = recent[recent.count - 2].above, let now = recent.last?.above,
           from >= Self.bottomRows, now < 0.5, !recent[recent.count - 2].finger, frame.fingerY == nil, !frame.moving {
            fail(.bottom, frame.time, state, String(
                format: "the scroll position went to the end from %.1f rows up with no finger down", from
            ))
        }
        // The position was at the end a frame ago: the picture there is a frame late, as the step check allows.
        let leftTheEnd = recent.count >= 2 && (recent[recent.count - 2].above ?? .infinity) < 0.5
        guard !leftTheEnd, let bottomPlace, let above = frame.aboveBottom.map({ $0 / rowHeight }),
              above >= Self.bottomRows,
              abs(Self.wrapped(above)) >= 1.5, abs(Self.wrapped(picture.place - bottomPlace)) <= 0.5
        else { return }
        fail(.bottom, frame.time, state, String(
            format: "drew the pane's bottom (row %.2f) with the scroll position %.1f rows above it",
            picture.place, above
        ))
    }

    private mutating func fail(_ kind: Kind, _ time: Double, _ state: State, _ detail: String) {
        counts[kind, default: 0] += 1
        if wrongAt != time { wrongFrames[state, default: 0] += 1 }
        wrongAt = time
        guard counts[kind, default: 0] <= Self.listed else { return }
        violations.append(Violation(kind: kind, time: time, state: state, detail: detail))
    }

    /// For the UI tests: frames and how many were read; frames in each state, the ticks and the wrong frames in each;
    /// each kind's count, then the first violations of each kind with the state they came in, in time order.
    var report: String {
        let order: [State] = [.drag, .still, .coast, .settled, .rest]
        let states = order.map { "\($0.rawValue)=\(stateFrames[$0] ?? 0)" }
        let tickFields = order.map { "\($0.rawValue)_ticks=\(ticks[$0] ?? 0)" }
        let wrongFields = order.map { "\($0.rawValue)_wrong=\(wrongFrames[$0] ?? 0)" }
        var lines = ["place frames=\(frames) read=\(readFrames) " + states.joined(separator: " ")
            + " bottom_known=\(bottomPlace == nil ? 0 : 1)",
            "place ticks " + tickFields.joined(separator: " "),
            "place wrong " + wrongFields.joined(separator: " ")]
        lines += Kind.allCases.map { "place \($0.rawValue) count=\(counts[$0] ?? 0)" }
        lines += violations.map {
            String(format: "place! %@ t=%.3f %@ %@", $0.kind.rawValue, $0.time, $0.state.rawValue, $0.detail)
        }
        return lines.joined(separator: "\n")
    }
}
#endif
