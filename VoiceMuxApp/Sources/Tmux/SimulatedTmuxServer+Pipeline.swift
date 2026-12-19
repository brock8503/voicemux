#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// The pipeline dashboard (`Redraw.pipelineEvery`): what each repaint prints, and in how many parts.
extension SimulatedTmuxServer {
    /// How many rows the pipeline dashboard paints without `pipeline_rows`, more than a screen holds.
    static let defaultPipelineRows = 98

    /// The pipeline dashboard's `count`th repaint, byte for byte as swarm/pipeline/pipeline-tui.py writes it: in one
    /// synchronized update, the cursor home, the screen and its history cleared, then every row joined by CR LF,
    /// with none after the last, so what doesn't fit scrolls into the history. Every third row carries the count, as
    /// its clock and counters change between repaints; the rest stay as they were. Each names its row as a `line`, so
    /// the scroll probe reads the top line of the picture drawn (`GhosttyScrollFrameOracle`).
    func pipelineRepaint(_ count: Int) -> String {
        pipelineRepaintParts(count, split: 1)[0]
    }

    /// `pipelineRepaint` in the `Redraw.pipelineSplit` parts a phone receives it in, an `%output` line each, split
    /// between rows (no more parts than rows): the clear and the first rows in the first, the update's end in the
    /// last. Joined again they are the same bytes. One part without `pipeline_split`.
    func pipelineRepaintParts(_ count: Int) -> [String] {
        pipelineRepaintParts(count, split: redraw.pipelineSplit ?? 1)
    }

    private func pipelineRepaintParts(_ count: Int, split: Int) -> [String] {
        let rows = (0..<(redraw.pipelineRows ?? Self.defaultPipelineRows)).map { row in
            let mark = redraw.pipelineMarks ? GhosttyRowMarks.escape(row: row, repaint: count) : ""
            return mark + (row % 3 == 0 ? "\\033[1mpipe line \(row) tick \(count)\\033[0m" : "pipe line \(row) steady")
        }
        let parts = max(1, min(split, rows.count))
        let newline = "\\015\\012"
        return (0..<parts).map { part in
            var text = rows[part * rows.count / parts..<(part + 1) * rows.count / parts].joined(separator: newline)
            text = part == 0 ? Self.beginSynchronizedUpdate + "\\033[H\\033[2J\\033[3J" + text : newline + text
            if part == parts - 1 { text += Self.endSynchronizedUpdate }
            return "%output %\(busyPane) " + text + "\n"
        }
    }
}
#endif
