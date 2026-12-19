#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// How the simulated server reads `VOICEMUX_UI_TEST_TMUX_REDRAW`: a table of what each item of the list sets.
extension SimulatedTmuxServer.Redraw {
    /// What one item sets, given the text after its `=`, nil without one.
    typealias Item = @Sendable (inout Self, String?) -> Void

    /// Each item the list may name, by its name. An item whose value it can't read clears what it sets, except the
    /// frame and stream rates, which keep the rate they had.
    static let items: [String: Item] = [
        "reprint_on_resize": { redraw, _ in redraw.reprintsOnResize = true },
        "clear_3j_after": { $0.clearAfter = seconds($1) },
        "straddle_live": { $0.straddleRows = positive($1).map { Int($0) } },
        "sync_block": { $0.syncBlock = milliseconds($1) },
        "spinner_fps": { $0.spinnerFPS = count($1) },
        "spinner_sync": { redraw, _ in redraw.spinnerSync = true },
        "alternate_after": { $0.alternateAfter = seconds($1) },
        "alternate_exit_after": { $0.alternateExitAfter = seconds($1) },
        "alternate_blank_last": { redraw, _ in redraw.alternateBlankLastRow = true },
        "wide_client_after": { $0.wideClientAfter = seconds($1) },
        "ink_live": { $0.inkRows = positive($1).map { max(Int($0), 5) } },
        "ink_hidden_cursor": { redraw, _ in redraw.inkHidesCursor = true },
        "ink_fps": { $0.inkFPS = count($1) ?? $0.inkFPS },
        "ink_stream": { $0.inkStream = positive($1) ?? $0.inkStream },
        "alt": { $0.altProgram = $1.flatMap(SimulatedTmuxServer.AlternateProgram.init(rawValue:)) },
        "alt_chunks": { $0.altChunks = $1.flatMap(AltChunks.init(fields:)) },
        "alt_fps": { $0.altFPS = count($1) ?? $0.altFPS },
        "alt_toggle": { $0.altToggle = positive($1) },
        "appends": { $0.appendRate = positive($1) },
        "long_line": { $0.longLineRate = positive($1) },
        "region_clear": { $0.regionClearEvery = seconds($1) },
        "repaint_every": { $0.repaintEvery = seconds($1) },
        "pipeline_every": { $0.pipelineEvery = seconds($1) },
        "pipeline_stall": { $0.pipelineStall = milliseconds($1) },
        "pipeline_marks": { redraw, _ in redraw.pipelineMarks = true },
        "pipeline_split": { $0.pipelineSplit = count($1).flatMap { $0 > 1 ? $0 : nil } },
        "pipeline_gap": { $0.pipelineGap = milliseconds($1) },
        "pipeline_rows": { $0.pipelineRows = count($1) },
        "sync": { redraw, _ in redraw.syncFrames = true },
        "pause_every": { $0.pauseEvery = seconds($1) },
        "client_pause": { redraw, _ in redraw.clientPause = true },
        "recapture_delay": { $0.recaptureDelay = milliseconds($1) },
        "redraw_delay": { $0.redrawDelay = milliseconds($1) ?? $0.redrawDelay },
        "rulers": { $0.rulerDelay = milliseconds($1) },
        "ink_box": { $0.inkBoxDelay = milliseconds($1) }
    ]

    /// The redraws `list` names, an item each; items it does not know, or without the value they need, are
    /// left out.
    init(list: String, reprintMilliseconds: Int? = nil) {
        self.init()
        for item in list.split(separator: ",") {
            let parts = item.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            Self.items[parts.first ?? ""]?(&self, parts.count > 1 ? parts[1] : nil)
        }
        if let reprintMilliseconds, reprintMilliseconds > 0 { reprintPacing = .milliseconds(reprintMilliseconds) }
    }

    /// The number `text` spells, if it's over zero.
    private static func positive(_ text: String?) -> Double? {
        text.flatMap(Double.init).flatMap { $0 > 0 ? $0 : nil }
    }

    /// The whole number `text` spells, if it's over zero once its fraction is dropped.
    private static func count(_ text: String?) -> Int? {
        positive(text).map { Int($0) }.flatMap { $0 > 0 ? $0 : nil }
    }

    private static func seconds(_ text: String?) -> Duration? {
        positive(text).map { .seconds($0) }
    }

    private static func milliseconds(_ text: String?) -> Duration? {
        positive(text).map { .milliseconds($0) }
    }
}

extension SimulatedTmuxServer.Redraw.AltChunks {
    /// `<n>:<ms>[:footer]`: more than one part, a gap of no less than zero, and the footer first if it says so.
    init?(fields text: String) {
        let fields = text.split(separator: ":")
        let numbers = fields.prefix(2).compactMap { Int($0) }
        guard numbers.count == 2, numbers[0] > 1, numbers[1] >= 0 else { return nil }
        self.init(count: numbers[0], gap: .milliseconds(numbers[1]), footerFirst: fields.dropFirst(2).first == "footer")
    }
}
#endif
