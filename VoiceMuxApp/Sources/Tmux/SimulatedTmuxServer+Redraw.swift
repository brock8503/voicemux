#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// The ways the simulated server's panes redraw, read from `VOICEMUX_UI_TEST_TMUX_REDRAW`.
extension SimulatedTmuxServer {
    /// The ways the panes' programs redraw, which the redraw-smoothness tests measure the app against. Each comes
    /// from one item of `VOICEMUX_UI_TEST_TMUX_REDRAW`, a comma-separated list such as
    /// `reprint_on_resize,sync_block=3000,spinner_fps=12`; times in seconds count from the client's attach.
    struct Redraw: Sendable, Equatable {
        /// `reprint_on_resize`: every change of the windows' size makes every pane clear its screen and history
        /// and print its lines again, `redrawDelay` later and paced over `reprintPacing`, as Ink does.
        var reprintsOnResize = false
        /// `clear_3j_after=<s>`: the busy pane streams lines, and this long after the attach clears its screen
        /// and history and prints them all again, as Ink does when its output no longer fits.
        var clearAfter: Duration?
        /// `straddle_live=<rows>`: the busy pane keeps a live region of this many rows, erased and drawn again
        /// every `straddleInterval`. Taller than the screen, its erase stops at the screen's top, so the region's
        /// top rows stay in history above the scrollback line and the rest are drawn again below them.
        var straddleRows: Int?
        /// `sync_block=<ms>`: every reprint goes inside one synchronized update (DEC mode 2026) this long, paced
        /// over it instead of `reprintPacing`.
        var syncBlock: Duration?
        /// `spinner_fps=<n>`: the busy pane draws a spinner on its cursor's row this many times a second, a footer
        /// that never goes quiet.
        var spinnerFPS: Int?
        /// `spinner_sync`: each spinner frame goes inside its own synchronized update (DEC mode 2026), as Claude Code
        /// (Ink) draws every frame, including those at the old size while it waits to reprint after a resize.
        var spinnerSync = false
        /// `alternate_after=<s>`: the busy pane switches to its alternate screen and fills it, as a full-screen
        /// program like vim does, and `list-panes` reports it there.
        var alternateAfter: Duration?
        /// `alternate_exit_after=<s>`: the busy pane leaves its alternate screen, as vim does on quitting, and
        /// `list-panes` reports it on the primary screen again.
        var alternateExitAfter: Duration?
        /// `wide_client_after=<s>`: a second client `wideClientColumns` wide attaches and holds every window at
        /// least that wide, as `reconnectColumns` does but without a reconnect.
        var wideClientAfter: Duration?
        /// `ink_live=<rows>`: the busy pane draws a live region of this many rows at its bottom, as Claude Code (Ink)
        /// does: every frame goes up over the region erasing each row, prints the lines streamed since the last frame,
        /// and draws the region again (a spinner, a box, a hint), `inkFPS` times a second.
        var inkRows: Int?
        /// `ink_hidden_cursor`: every live region frame hides the terminal's cursor, as a program that draws its own
        /// input line's cursor does, so the pane's frames show no cursor at all.
        var inkHidesCursor = false
        /// `ink_fps=<n>`: the live region's frames a second.
        var inkFPS = 15
        /// `ink_stream=<n>`: numbered lines a second the live region's frames print above it.
        var inkStream = 4.0
        /// `alt=<editor|repaint|pager|burst>`: the busy pane runs a full-screen program on its alternate screen,
        /// modelled by what it does, not by name (`AlternateProgram`), `altFPS` frames a second.
        var altProgram: AlternateProgram?
        /// `alt_fps=<n>`: the alternate-screen program's frames a second.
        var altFPS = 10
        /// `alt_chunks=<n>:<ms>[:footer]`: the program's repaint for a new width reaches the client in `n` parts,
        /// this long apart, as a slow or lossy link delivers it, instead of all at once; with `footer` the program
        /// draws its last row first, then its body, as htop and lazygit do.
        var altChunks: AltChunks?
        struct AltChunks: Sendable, Equatable {
            let count: Int
            let gap: Duration
            var footerFirst = false
        }
        /// `alt_toggle=<s>`: the program runs this long, quits back to the shell's primary screen for as long, and
        /// runs again, over and over; nil runs it for good.
        var altToggle: Double?
        /// `appends=<n>`: the busy pane prints this many numbered lines a second, in a part every `appendInterval`.
        var appendRate: Double?
        /// `long_line=<n>`: the busy pane prints long lines (`lineWidth` long, 80 without it) this many characters a
        /// second, in a part every `appendInterval`, so its cursor walks along the rows with no input.
        var longLineRate: Double?
        /// `region_clear=<s>`: every this often the appending pane erases its bottom `regionClearRows` rows and prints
        /// them again, as a progress display does.
        var regionClearEvery: Duration?
        /// `sync`: every frame of the live region, the alternate screen and the region clear goes inside its own
        /// synchronized update (DEC mode 2026).
        var syncFrames = false
        /// `rulers=<ms>`: every pane runs a full-screen program that draws its rows as wide as the pane (a ruler of
        /// `=`), as a TUI does, and draws them again this long after tmux gives the pane a new width. A zoomed window's
        /// hidden pane keeps its split width, so a switch to it shows its rows at that width until it draws again.
        var rulerDelay: Duration?
        /// `ink_box=<ms>`: every pane runs Claude Code (Ink) on its primary screen, which draws its input box as wide as
        /// the pane and, this long after tmux gives the pane a new width, clears the screen and history and draws it
        /// again inside a synchronized update. Like `rulers`, a zoomed window's hidden pane shows its box at the split
        /// width until it draws again.
        var inkBoxDelay: Duration?
        /// The delay before a pane's program draws again at a new width (`rulers` or `ink_box`), nil for neither.
        var widthRedrawDelay: Duration? { rulerDelay ?? inkBoxDelay }

        /// The program tmux names for a pane whose redraws model one that reprints on the primary screen: pi for
        /// `rulers`, Claude Code for `ink_live` and `ink_box`. Every pane's, as the busy pane is whichever is active.
        var program: String? {
            if rulerDelay != nil { return "pi" }
            if inkRows != nil || inkBoxDelay != nil { return "claude" }
            return nil
        }
        /// `pause_every=<s>`: tmux pauses the busy pane this often, as a slow link makes it (`pause-after`): `%pause`,
        /// then nothing from the pane until the client recaptures it.
        var pauseEvery: Duration?
        /// `client_pause`: the server is tmux 3.4, so the client pauses a pane before it recaptures it, which tmux
        /// answers with `%pause` and, at the client's continue, `%continue`, sending none of the pane's output between.
        var clientPause = false
        /// `recapture_delay=<ms>`: a paused pane's capture is answered this much later, as a slow server's was, and every
        /// reply after it waits for it. Implies `client_pause`.
        var recaptureDelay: Duration?
        /// Whether the client pauses a pane for its recapture (`client_pause`, `recapture_delay`).
        var pausesForRecaptures: Bool { clientPause || recaptureDelay != nil }
        /// How often the appending pane prints its next part.
        var appendInterval: Duration = .milliseconds(50)
        /// The rows a region clear erases and prints again.
        static let regionClearRows = 10
        /// `VOICEMUX_UI_TEST_TMUX_REPRINT_MS`: how long a reprint takes, from its clear to its last line.
        var reprintPacing: Duration = .milliseconds(1500)
        /// How long after a resize a pane's program redraws, as Ink waits before it reprints.
        var redrawDelay: Duration = .milliseconds(150)
        /// How often a paced reprint sends its next part.
        var reprintFrame: Duration = .milliseconds(50)
        /// How often the busy pane streams a line while `clearAfter` is set.
        var streamInterval: Duration = .milliseconds(100)
        /// How often the straddling live region is erased and drawn again.
        var straddleInterval: Duration = .milliseconds(250)

        init() {}

        /// The redraws `list` names, an item each; items it does not know, or without the value they need, are
        /// left out.
        init(list: String, reprintMilliseconds: Int? = nil) {
            for item in list.split(separator: ",") {
                let parts = item.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                let value = parts.count > 1 ? Double(parts[1]).flatMap { $0 > 0 ? $0 : nil } : nil
                switch parts.first {
                case "reprint_on_resize": reprintsOnResize = true
                case "clear_3j_after": clearAfter = value.map { .seconds($0) }
                case "straddle_live": straddleRows = value.map { Int($0) }
                case "sync_block": syncBlock = value.map { .milliseconds($0) }
                case "spinner_fps": spinnerFPS = value.map { Int($0) }.flatMap { $0 > 0 ? $0 : nil }
                case "spinner_sync": spinnerSync = true
                case "alternate_after": alternateAfter = value.map { .seconds($0) }
                case "alternate_exit_after": alternateExitAfter = value.map { .seconds($0) }
                case "wide_client_after": wideClientAfter = value.map { .seconds($0) }
                case "ink_live": inkRows = value.map { max(Int($0), 5) }
                case "ink_hidden_cursor": inkHidesCursor = true
                case "ink_fps": inkFPS = value.map { Int($0) }.flatMap { $0 > 0 ? $0 : nil } ?? inkFPS
                case "ink_stream": inkStream = value ?? inkStream
                case "alt": altProgram = parts.count > 1 ? AlternateProgram(rawValue: parts[1]) : nil
                case "alt_chunks":
                    let fields = parts.count > 1 ? parts[1].split(separator: ":") : []
                    let chunk = fields.prefix(2).compactMap { Int($0) }
                    altChunks = chunk.count == 2 && chunk[0] > 1 && chunk[1] >= 0
                        ? AltChunks(
                            count: chunk[0], gap: .milliseconds(chunk[1]), footerFirst: fields.dropFirst(2).first == "footer"
                        ) : nil
                case "alt_fps": altFPS = value.map { Int($0) }.flatMap { $0 > 0 ? $0 : nil } ?? altFPS
                case "alt_toggle": altToggle = value
                case "appends": appendRate = value
                case "long_line": longLineRate = value
                case "region_clear": regionClearEvery = value.map { .seconds($0) }
                case "sync": syncFrames = true
                case "pause_every": pauseEvery = value.map { .seconds($0) }
                case "client_pause": clientPause = true
                case "recapture_delay": recaptureDelay = value.map { .milliseconds($0) }
                case "rulers": rulerDelay = value.map { .milliseconds($0) }
                case "ink_box": inkBoxDelay = value.map { .milliseconds($0) }
                default: break
                }
            }
            if let reprintMilliseconds, reprintMilliseconds > 0 { reprintPacing = .milliseconds(reprintMilliseconds) }
        }
    }
}
#endif
