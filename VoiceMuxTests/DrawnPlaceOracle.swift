import Foundation

/// One reading of the picture a pane shows, taken when the renderer published a frame (`frame`) or between the
/// finger's steps (`tick`), when the picture can move with no new frame: the surface or a held picture moved.
struct DrawnPlaceSample: Equatable {
    enum Source: String {
        case frame
        case tick
    }

    enum Reading: Equatable {
        /// The numbered line at the window's top edge, with the part of a row scrolled past it (line 98 a third
        /// gone is 98.33), and the last line the window shows: from the scroll state the frame was DRAWN at, the
        /// one thing a frame says of its rows. Row k of the screen is `line k + 1`, before a reprint and after.
        case rows(top: Double, lastLine: Int)
        /// The frame's text, read fresh, shows no numbered line in the window: a blank picture.
        case blank
        /// The picture could not be read, and why. Never a pass: see `DrawnPlaceOracle.readabilityFailures`.
        case unreadable(String)
    }

    /// Seconds since the recording began.
    var time: Double
    /// The rows the finger (or a coast) has carried the picture toward older lines since the recording began.
    var finger: Double
    var fingerDown: Bool
    /// A held picture stood in for the terminal: the reading is that picture's, where it sat.
    var held: Bool
    var source: Source
    var reading: Reading
    /// The cross-check of the frame's text against its row numbers. Never the place itself.
    var text: DrawnTextCheck = .unread("no text was read")
    /// The line at the window's top edge by the frame's text, read fresh (`DrawnPlaceOracle.textTop`); nil when
    /// none was. Unlike `reading`, it holds when the rows' numbers stop naming the lines.
    var textTop: Double?
}

/// What the terminal's text said of a frame's rows. The text is read from the LIVE terminal a main turn after the
/// frame (see `ScrollReplayHarness`), so it is the frame's only while no feed stood between the two.
enum DrawnTextCheck: Equatable {
    /// The first numbered row in the window reads the line its row number says.
    case agrees
    /// It reads another line: rows are not `line k + 1`, so the offsets do not name the lines. A failure.
    case disagrees(String)
    /// Read fresh, and no row in the window is numbered.
    case blank
    /// A feed was in flight at the frame, or came before the read: the text may be a newer screen's. Not used.
    case stale
    case unread(String)
}

/// The feeds around a frame and the read of its text: pumps sent and feeds finished as the frame was published,
/// and pumps sent by the time its text was read.
struct DrawnTextRead: Equatable {
    var pumpedAtFrame: Int
    var fedAtFrame: Int
    var pumpedAtRead: Int

    /// Whether text read then is the frame's: no feed was in flight as it was drawn, and none was sent since.
    var isFresh: Bool { pumpedAtFrame == fedAtFrame && pumpedAtRead == pumpedAtFrame }
}

/// Judges where a pane's picture was drawn, sample by sample, against where the finger put it. It knows nothing of
/// how the place is kept (Ghostty's viewport pin, an anchor, a held frame): only numbered lines on screen and the
/// finger's travel, so it holds for a fix in the fork and for one in the app alike.
///
/// The place is the scroll state each frame was drawn at, never text read from the live terminal: that text is a
/// cross-check (`textFailures`), dropped as stale when a feed stood between the frame and the read.
///
/// Every check returns its failures as messages naming the sample, its time, and the expected and drawn lines; an
/// empty list passes. Unreadable samples are skipped by the place checks and counted by `readabilityFailures`,
/// which a test must also run, so a run that read nothing cannot pass.
struct DrawnPlaceOracle {
    private(set) var samples: [DrawnPlaceSample] = []
    private(set) var marks: [String: Double] = [:]
    /// Lines that head the log: what a reader must know before taking a pass as evidence (a coast the harness
    /// played, not UIKit).
    private(set) var notes: [String] = []

    /// A float's error in a place, in rows: under a pixel.
    static let epsilon = 0.05

    mutating func record(_ sample: DrawnPlaceSample) {
        samples.append(sample)
    }

    mutating func note(_ line: String) {
        if !notes.contains(line) { notes.append(line) }
    }

    /// Names a moment (`clear`), for a window of samples after it.
    mutating func mark(_ name: String, at time: Double) {
        marks[name] = time
    }

    /// The samples from a mark on, for `seconds` or to the end. Nil for a mark never made, which every check
    /// reports as a failure of its own.
    func window(from mark: String, seconds: Double? = nil) -> ClosedRange<Double>? {
        guard let start = marks[mark] else { return nil }
        let end = seconds.map { start + $0 } ?? max(samples.last?.time ?? start, start)
        return start...end
    }

    /// The line at the window's top before the finger moved: the first sample that read rows.
    var origin: Double? {
        for sample in samples {
            if case .rows(let top, _) = sample.reading { return top + sample.finger }
        }
        return nil
    }

    /// How far the finger moved, both ways added, over the samples in `times`.
    func fingerMoved(in times: ClosedRange<Double>) -> Double {
        let fingers = samples.filter { times.contains($0.time) }.map(\.finger)
        return zip(fingers, fingers.dropFirst()).reduce(0) { $0 + abs($1.1 - $1.0) }
    }

    // MARK: Checks

    /// Continuity: between consecutive readable samples the top line moves no more than the finger did, plus
    /// `slackRows` (0 with the finger still or lifted). The finger's travel counts from `lag` seconds before the
    /// earlier sample, since a frame shows a move a frame or two after the finger made it. A blank picture fails.
    func continuityFailures(
        slackRows: Double = 1, lag: Double = 0.1, in times: ClosedRange<Double>? = nil
    ) -> [String] {
        var failures: [String] = []
        var previous: (index: Int, top: Double)?
        for (index, sample) in samples.enumerated() where times?.contains(sample.time) ?? true {
            switch sample.reading {
            case .unreadable:
                continue
            case .blank:
                failures.append("\(describe(index)): drew no numbered line")
            case .rows(let top, _):
                if let last = previous, let failure = step(from: last, to: (index, top), slackRows, lag) {
                    failures.append(failure)
                }
                previous = (index, top)
            }
        }
        return failures
    }

    /// The failure, if any, of the picture's move between two readable samples.
    private func step(
        from previous: (index: Int, top: Double), to next: (index: Int, top: Double), _ slackRows: Double, _ lag: Double
    ) -> String? {
        let finger = fingerMoved(in: (samples[previous.index].time - lag)...samples[next.index].time)
        let moved = abs(next.top - previous.top)
        guard moved > finger + slackRows + Self.epsilon else { return nil }
        return "\(describe(next.index)): drawn top line \(Self.text(next.top)), after \(Self.text(previous.top)) at "
            + "sample \(previous.index): moved \(Self.text(moved)) rows while the finger moved "
            + "\(Self.text(finger)), so expected at most \(Self.text(finger + slackRows))"
    }

    /// Never the bottom: no sample shows the pane's last line (`bottomLine`) while the finger is above it. Run it
    /// only over samples where the finger's place is above the bottom, which every scenario here keeps.
    func bottomFailures(bottomLine: Int, in times: ClosedRange<Double>? = nil) -> [String] {
        guard let origin else { return ["no sample read rows, so no place to judge the bottom from"] }
        return samples.enumerated().compactMap { index, sample in
            guard times?.contains(sample.time) ?? true, case .rows(let top, let lastLine) = sample.reading,
                  lastLine >= bottomLine
            else { return nil }
            return "\(describe(index)): drew the pane's last line \(bottomLine) (top line \(Self.text(top))) "
                + "while the finger's place was top line \(Self.text(origin - sample.finger))"
        }
    }

    /// The place: each readable sample's top line is the one the finger's travel predicts from `origin`, within
    /// `slackRows`. The prediction spans the finger's places over the last `lag` seconds, for a frame still
    /// catching up. Over a window after a clear this is "the place came back, and stayed".
    func placeFailures(slackRows: Double = 1, lag: Double = 0.1, in times: ClosedRange<Double>? = nil) -> [String] {
        guard let origin else { return ["no sample read rows, so no place to predict from"] }
        return samples.enumerated().compactMap { index, sample in
            guard times?.contains(sample.time) ?? true, case .rows(let top, _) = sample.reading else { return nil }
            let recent = samples.filter { ((sample.time - lag)...sample.time).contains($0.time) }.map(\.finger)
            let lowest = origin - (recent.max() ?? sample.finger)
            let highest = origin - (recent.min() ?? sample.finger)
            let off = max(lowest - top, top - highest, 0)
            guard off > slackRows + Self.epsilon else { return nil }
            return "\(describe(index)): drawn top line \(Self.text(top)), expected \(Self.text(lowest)) to "
                + "\(Self.text(highest)) (the finger \(Self.text(sample.finger)) rows up from line "
                + "\(Self.text(origin))): \(Self.text(off)) rows off"
        }
    }

    /// The finger still moves the picture: from the first to the last readable sample in `times` the picture moved
    /// as far as the finger did, within `slackRows`. A window in which the finger moved under `minimumRows` proves
    /// nothing and fails, as does one with fewer than two readable samples.
    func movementFailures(
        in times: ClosedRange<Double>?, slackRows: Double = 1, minimumRows: Double = 2
    ) -> [String] {
        guard let times else { return ["no window to judge the finger's moves in: its mark was never made"] }
        let read = samples.enumerated().compactMap { index, sample -> (index: Int, top: Double)? in
            guard times.contains(sample.time), case .rows(let top, _) = sample.reading else { return nil }
            return (index, top)
        }
        guard let first = read.first, let last = read.last, first.index != last.index else {
            return ["fewer than two readable samples from \(Self.text(times.lowerBound)) s to "
                + "\(Self.text(times.upperBound)) s: nothing shows the finger moving the picture"]
        }
        let finger = samples[last.index].finger - samples[first.index].finger
        let drawn = first.top - last.top
        guard abs(finger) >= minimumRows else {
            return ["the finger moved only \(Self.text(finger)) rows from sample \(first.index) to \(last.index): "
                + "too little to show it moves the picture"]
        }
        guard abs(drawn - finger) > slackRows + Self.epsilon else { return [] }
        return ["\(describe(first.index)) to \(describe(last.index)): the finger moved \(Self.text(finger)) rows "
            + "and the picture \(Self.text(drawn)) (top line \(Self.text(first.top)) to \(Self.text(last.top)))"]
    }

    /// Readability: unreadable samples are never passes. Fails when `times` holds no sample, when none of its
    /// samples could be read, or when more than `maximumUnreadableShare` of them could not, with the reasons.
    func readabilityFailures(in times: ClosedRange<Double>?, maximumUnreadableShare: Double = 0.5) -> [String] {
        guard let times else { return ["no window to count readable samples in: its mark was never made"] }
        let window = samples.filter { times.contains($0.time) }
        let span = "from \(Self.text(times.lowerBound)) s to \(Self.text(times.upperBound)) s"
        guard !window.isEmpty else { return ["no samples \(span)"] }
        var reasons: [String: Int] = [:]
        for sample in window {
            if case .unreadable(let reason) = sample.reading { reasons[reason, default: 0] += 1 }
        }
        let unreadable = reasons.values.reduce(0, +)
        let why = reasons.sorted { $0.key < $1.key }.map { "\($0.value) x \($0.key)" }.joined(separator: "; ")
        if unreadable == window.count { return ["none of the \(window.count) samples \(span) could be read: \(why)"] }
        guard Double(unreadable) > Double(window.count) * maximumUnreadableShare else { return [] }
        return ["\(unreadable) of the \(window.count) samples \(span) could not be read: \(why)"]
    }

    /// The text cross-check: every sample whose fresh text reads another line than its row number says. With one,
    /// the frame's offsets do not name the lines and no place above can be trusted.
    func textFailures(in times: ClosedRange<Double>? = nil) -> [String] {
        samples.enumerated().compactMap { index, sample in
            guard times?.contains(sample.time) ?? true, case .disagrees(let how) = sample.text else { return nil }
            return "\(describe(index)): the frame's text is not its rows': \(how)"
        }
    }

    // MARK: Reading a frame

    /// A row showing under a pixel isn't counted.
    private static let sliver = 0.01

    /// What a window shows of a frame, from the frame's scroll state alone: `firstRow` and `lastRow` are the
    /// window's top and bottom edges in rows from the history's top (the frame's offset, the part of a row it was
    /// scrolled, and where the window falls on it). Row k is `line k + 1`.
    static func reading(firstRow: Double, lastRow: Double) -> DrawnPlaceSample.Reading {
        guard firstRow >= 0, lastRow > firstRow else { return .unreadable("the window is off the frame's rows") }
        return .rows(top: firstRow + 1, lastLine: Int((lastRow - sliver).rounded(.up)))
    }

    /// The cross-check of `rows`, text read from the terminal from row `offset` on, against the same window.
    /// Text not fresh (`DrawnTextRead.isFresh`) is `stale` whatever it says: it is never taken as the frame's.
    static func textCheck(
        rows: [String]?, offset: Int, firstRow: Double, lastRow: Double, read: DrawnTextRead
    ) -> DrawnTextCheck {
        guard read.isFresh else { return .stale }
        guard let rows else { return .unread("the kit read no rows for the frame") }
        let top = Int((firstRow + sliver).rounded(.down))
        let bottom = Int((lastRow - sliver).rounded(.up)) - 1
        guard top <= bottom else { return .unread("the window is off the frame's rows") }
        let numbered = (top...bottom).compactMap { row -> (row: Int, line: Int)? in
            guard rows.indices.contains(row - offset), let line = lineNumber(in: rows[row - offset]) else { return nil }
            return (row, line)
        }
        guard let first = numbered.first else { return .blank }
        return first.line == first.row + 1
            ? .agrees : .disagrees("row \(first.row) reads line \(first.line), not line \(first.row + 1)")
    }

    /// The number of a numbered line (`line 98`), from the row's first `line K`.
    static func lineNumber(in row: String) -> Int? {
        guard let range = row.range(of: "line ") else { return nil }
        return Int(row[range.upperBound...].prefix { $0.isNumber })
    }

    // MARK: Messages

    /// The notes, a tally of the text cross-check, then every sample on a line of its own: attached to each run.
    var log: String {
        var tally: [String: Int] = [:]
        for sample in samples { tally[Self.name(of: sample.text), default: 0] += 1 }
        let texts = tally.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")
        let lines = samples.indices.map { index -> String in
            let sample = samples[index]
            let head = "\(describe(index)) finger \(Self.text(sample.finger)), text \(Self.name(of: sample.text)): "
            switch sample.reading {
            case .rows(let top, let lastLine):
                let text = sample.textTop.map { ", text's top line \(Self.text($0))" } ?? ""
                return head + "top line \(Self.text(top)), last line \(lastLine)" + text
            case .blank:
                return head + "blank"
            case .unreadable(let reason):
                return head + "unreadable, \(reason)"
            }
        }
        return (notes + ["text cross-check: \(texts.isEmpty ? "no samples" : texts)"] + lines).joined(separator: "\n")
    }

    private static func name(of check: DrawnTextCheck) -> String {
        switch check {
        case .agrees: return "agrees"
        case .disagrees: return "DISAGREES"
        case .blank: return "blank"
        case .stale: return "stale (a feed stood between the frame and the read)"
        case .unread: return "unread"
        }
    }

    func describe(_ index: Int) -> String {
        let sample = samples[index]
        let finger = sample.fingerDown ? "finger down" : "finger up"
        let held = sample.held ? ", held picture" : ""
        return "sample \(index) at \(Self.text(sample.time)) s (\(sample.source.rawValue), \(finger)\(held))"
    }

    static func text(_ value: Double) -> String {
        String(format: "%.2f", value)
    }
}
