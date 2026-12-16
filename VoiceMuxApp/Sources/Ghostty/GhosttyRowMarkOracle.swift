#if DEBUG
/// Checks the rows of each frame on screen, as their marks (`GhosttyRowMarks`) read from its pixels, against the rows
/// the program wrote: down the picture each row is the one after the row above, every row comes from one repaint, and
/// no band of the picture is a blend of two. It records each way a frame went wrong:
/// - `order`: a row not the one after the row above it, or one row twice its height: a row drawn twice, a stale
///   row, or rows missing;
/// - `mixed`: rows from two repaints in one frame, which a synchronized repaint never shows;
/// - `blend`: a band of mixed colours where a mark is, two pictures over each other;
/// - `short`: a row inside the picture much shorter than its neighbours, rows drawn over each other part of the way.
/// Each counts apart while the user scrolls (a finger on the pane, or a fling coasting) and at rest.
struct GhosttyRowMarkOracle: Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case order, mixed, blend, short
    }

    /// What one row of pixels shows where the marks are.
    enum Reading: Equatable, Sendable {
        /// A whole mark, its code.
        case code(Int)
        /// Mixed colours where a mark would be.
        case blend
        /// No mark: background, text, chrome.
        case none
    }

    /// A run of pixel rows that read the same, top first.
    struct Band: Equatable, Sendable {
        var reading: Reading
        var top: Int
        var height: Int
    }

    struct Violation: Equatable, Sendable {
        var kind: Kind
        var time: Double
        var moving: Bool
        var detail: String
    }

    /// The fewest pixels in a row a digit or a blend must span to count, past the soft edges between cells.
    static let minimumRun = 3
    /// The fewest pixel rows a blend must span to count.
    static let minimumBlendRows = 2
    /// A blend with no mark above it or none below it, shorter than this, is the picture's edge smoothed between two
    /// pixels, as a scroll leaves it at a fraction of a point, not two pictures.
    static let edgeBlendRows = 4
    /// A row inside the picture shorter than this share of the frame's usual row is `short`.
    static let shortShare = 0.6
    /// A row inside the picture taller than this share of the usual row is one row drawn twice (`order`).
    static let tallShare = 1.6
    /// Violations the report lists in full; the rest only count.
    static let listed = 30

    private(set) var frames = 0
    private(set) var movingFrames = 0
    /// Frames with at least `markedRows` marks read: a probe that reads none checks nothing.
    private(set) var markedFrames = 0
    static let markedRows = 3
    private(set) var counts: [Kind: (moving: Int, rest: Int)] = [:]
    private(set) var violations: [Violation] = []

    /// What a row of pixels, left to right, shows: a mark when `GhosttyRowMarks.cells` digit runs come first, a blend
    /// when a run of mixed colour comes before them or among them. Runs shorter than `minimumRun`, the soft edges
    /// between cells, don't count. Each pixel is red, green, blue.
    static func reading(of pixels: [GhosttyRowMarks.Pixel]) -> Reading {
        enum Shade: Equatable { case digit(Int), blend, other }
        struct Run {
            var shade: Shade
            var length: Int
        }
        var runs: [Run] = []
        for pixel in pixels {
            let shade: Shade = GhosttyRowMarks.digit(pixel).map { .digit($0) }
                ?? (GhosttyRowMarks.isBlend(pixel) ? .blend : .other)
            if let last = runs.last, last.shade == shade {
                runs[runs.count - 1].length += 1
            } else {
                runs.append(Run(shade: shade, length: 1))
            }
        }
        var digits: [Int] = []
        for run in runs where run.length >= minimumRun {
            switch run.shade {
            case .blend:
                return .blend
            case let .digit(digit):
                // Two runs of one digit with a soft edge between them are one cell.
                if digits.last != digit { digits.append(digit) }
                if digits.count == GhosttyRowMarks.cells {
                    return GhosttyRowMarks.code(digits: digits).map { .code($0) } ?? .none
                }
            case .other:
                // Background before the mark is the pane's padding; after it began, the mark is cut.
                if !digits.isEmpty { return .none }
            }
        }
        return .none
    }

    /// The bands `readings` make, top first, one reading a pixel row.
    static func bands(_ readings: [Reading]) -> [Band] {
        var bands: [Band] = []
        for (index, reading) in readings.enumerated() {
            if let last = bands.last, last.reading == reading, last.top + last.height == index {
                bands[bands.count - 1].height += 1
            } else {
                bands.append(Band(reading: reading, top: index, height: 1))
            }
        }
        return bands
    }

    /// Checks one frame's pixel rows (`readings`, top first) at `time`, the user scrolling it or not.
    mutating func observe(_ readings: [Reading], time: Double, moving: Bool) {
        frames += 1
        if moving { movingFrames += 1 }
        let bands = Self.bands(readings)
        let marks = bands.filter { if case .code = $0.reading { true } else { false } }
        if marks.count >= Self.markedRows { markedFrames += 1 }
        for problem in Self.problems(in: bands) {
            var count = counts[problem.kind] ?? (0, 0)
            if moving { count.moving += 1 } else { count.rest += 1 }
            counts[problem.kind] = count
            if violations.count < Self.listed {
                violations.append(Violation(kind: problem.kind, time: time, moving: moving, detail: problem.detail))
            }
        }
    }

    /// Whether `band` is short and has no mark above it or none below it: the picture's edge, not inside it.
    static func isPictureEdge(_ band: Band, in bands: [Band]) -> Bool {
        let markTops = bands.compactMap { if case .code = $0.reading { $0.top } else { nil } }
        return band.height < edgeBlendRows
            && !(markTops.contains { $0 < band.top } && markTops.contains { $0 > band.top })
    }

    /// Each way a frame's `bands` go wrong, at most once a kind.
    static func problems(in bands: [Band]) -> [(kind: Kind, detail: String)] {
        var problems: [Kind: String] = [:]
        struct Mark {
            var band: Band
            var code: Int
        }
        let marks = bands.compactMap { band -> Mark? in
            if case let .code(code) = band.reading { return Mark(band: band, code: code) }
            return nil
        }
        if let blend = bands.first(where: {
            $0.reading == .blend && $0.height >= minimumBlendRows && !isPictureEdge($0, in: bands)
        }) {
            problems[.blend] = "y=\(blend.top) h=\(blend.height)"
        }
        let repaints = Set(marks.map { GhosttyRowMarks.repaint(of: $0.code) })
        if repaints.count > 1 {
            problems[.mixed] = "repaints \(repaints.sorted())"
        }
        // Rows next to each other in the picture, with nothing between them but soft edges, follow on.
        for (upper, lower) in zip(marks, marks.dropFirst()) {
            let gap = lower.band.top - (upper.band.top + upper.band.height)
            guard gap < minimumRun else { continue }
            let above = GhosttyRowMarks.row(of: upper.code)
            let below = GhosttyRowMarks.row(of: lower.code)
            if below != GhosttyRowMarks.next(after: above) {
                problems[.order] = problems[.order] ?? "y=\(lower.band.top) row \(above) then \(below)"
            }
        }
        // Inside the picture, not its first or last mark, which the strip's edges may cut.
        let heights = marks.map(\.band.height).sorted()
        if marks.count >= 3 {
            let usual = Double(heights[heights.count / 2])
            for mark in marks.dropFirst().dropLast() {
                let height = Double(mark.band.height)
                let row = GhosttyRowMarks.row(of: mark.code)
                let detail = "y=\(mark.band.top) row \(row) h=\(mark.band.height) of \(Int(usual))"
                if height < usual * shortShare {
                    problems[.short] = problems[.short] ?? detail
                } else if height > usual * tallShare {
                    // One row twice, one under the other: a single band twice as tall.
                    problems[.order] = problems[.order] ?? "twice " + detail
                }
            }
        }
        return Kind.allCases.compactMap { kind in problems[kind].map { (kind, $0) } }
    }

    /// For the UI tests: frames read, then each kind's count while moving and at rest, then the first violations.
    var report: String {
        var lines = ["rows frames=\(frames) moving=\(movingFrames) marked=\(markedFrames)"]
        for kind in Kind.allCases {
            let count = counts[kind] ?? (0, 0)
            lines.append("rows \(kind.rawValue) moving=\(count.moving) rest=\(count.rest)")
        }
        for violation in violations {
            let state = violation.moving ? "moving" : "rest"
            lines.append(String(format: "rows! %@ t=%.3f %@ %@", violation.kind.rawValue, violation.time, state,
                                violation.detail))
        }
        return lines.joined(separator: "\n")
    }
}
#endif
