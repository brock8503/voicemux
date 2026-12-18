import Foundation

/// The place by the frame's TEXT, not its rows' numbers: what the rows on screen say. The row checks take row k for
/// `line k + 1`, which a reprint whose rows land elsewhere breaks; these read the lines themselves, so a jump to
/// other text fails whatever the rows' numbers say.
extension DrawnPlaceOracle {
    /// A row showing under this much isn't counted, as in `textCheck`.
    private static let textSliver = 0.01

    /// The line at the window's top edge by `rows`, the text read from row `offset` on: the window's first
    /// numbered row's line, less the rows between it and the edge. Nil for text not fresh
    /// (`DrawnTextRead.isFresh`), none read, or no numbered row in the window.
    static func textTop(
        rows: [String]?, offset: Int, firstRow: Double, lastRow: Double, read: DrawnTextRead
    ) -> Double? {
        guard read.isFresh, let rows else { return nil }
        let top = Int((firstRow + textSliver).rounded(.down))
        let bottom = Int((lastRow - textSliver).rounded(.up)) - 1
        guard top <= bottom else { return nil }
        for row in top...bottom where rows.indices.contains(row - offset) {
            if let line = lineNumber(in: rows[row - offset]) {
                return Double(line) - (Double(row) - firstRow)
            }
        }
        return nil
    }

    /// Continuity by the text: between consecutive samples whose text was read fresh (`textTop`), the line at the
    /// window's top moves no more than the finger did, plus `slackRows`, the finger's travel counted from `lag`
    /// seconds before the earlier sample. Fails too when fewer than `minimumSamples` in `times` had text, so a run
    /// that read none cannot pass.
    func textContinuityFailures(
        slackRows: Double = 1, lag: Double = 0.1, in times: ClosedRange<Double>? = nil, minimumSamples: Int = 10
    ) -> [String] {
        let read = samples.enumerated().compactMap { index, sample -> (index: Int, top: Double)? in
            guard times?.contains(sample.time) ?? true, let top = sample.textTop else { return nil }
            return (index, top)
        }
        var failures: [String] = []
        if read.count < minimumSamples {
            failures.append("only \(read.count) sample(s) had fresh text, under \(minimumSamples): too few to judge")
        }
        for (previous, next) in zip(read, read.dropFirst()) {
            let finger = fingerMoved(in: (samples[previous.index].time - lag)...samples[next.index].time)
            let moved = abs(next.top - previous.top)
            guard moved > finger + slackRows + Self.epsilon else { continue }
            failures.append(
                "\(describe(next.index)): the text's top line \(Self.text(next.top)), after "
                    + "\(Self.text(previous.top)) at sample \(previous.index): moved \(Self.text(moved)) rows while "
                    + "the finger moved \(Self.text(finger)), so expected at most \(Self.text(finger + slackRows))"
            )
        }
        return failures
    }
}
