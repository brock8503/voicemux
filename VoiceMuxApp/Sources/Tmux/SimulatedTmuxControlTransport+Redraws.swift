#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// The simulated transport's redraws: the timed and live ones its server's `Redraw` asks for, and replays.
extension SimulatedTmuxControlTransport {
    /// The one-off redraws `SimulatedTmuxServer.Redraw` times from the attach: the busy pane's full clear, its
    /// switch to the alternate screen, and the wider second client.
    func scheduleTimedRedraws() {
        let redraw = server.redraw
        if redraw.widthRedrawDelay != nil {
            // Once the client has a terminal for each pane, as the scrollback's output waits for.
            after(.seconds(2)) { $0.drawRulersAtTheirWidths() }
        }
        after(redraw.clearAfter) { transport in
            let pane = transport.server.busyPane
            await transport.play(transport.server.reprint(of: [pane]), reprinting: [pane])
        }
        after(redraw.alternateAfter) { $0.yield($0.server.enterAlternateScreen()) }
        after(redraw.alternateExitAfter) { transport in
            let exit = transport.server.leaveAlternateScreen()
            if !exit.isEmpty { transport.yield(exit) }
        }
        after(redraw.wideClientAfter) { transport in
            let resizes = transport.server.resizes
            transport.yield(transport.server.attachWideClient())
            if transport.server.resizes != resizes { transport.redrawAfterResize() }
        }
    }

    /// Runs `redraw` `delay` after now, unless the connection has ended by then; with no delay, never.
    private func after(
        _ delay: Duration?, _ redraw: @escaping @Sendable (isolated SimulatedTmuxControlTransport) async -> Void
    ) {
        guard let delay else { return }
        Task {
            try? await Task.sleep(for: delay)
            guard !self.finished else { return }
            await redraw(self)
        }
    }

    /// Each pane draws its rulers at its width, which later width changes redraw them from.
    private func drawRulersAtTheirWidths() {
        let widths = server.paneWidths
        server.rulerWidths = widths
        rulerTargets = widths
        yield(widths.sorted { $0.key < $1.key }.map { server.rulerScreen(of: $0.key, width: $0.value) }.joined())
    }

    /// The redraws that repeat for as long as the connection lasts, from once the panes have printed: the busy
    /// pane's streamed lines, its spinner and its straddling live region.
    func startLiveRedraws() {
        panesHavePrinted = true
        let redraw = server.redraw
        if redraw.clearAfter != nil { repeatEvery(redraw.streamInterval, .stream) }
        if let fps = redraw.spinnerFPS { repeatEvery(.seconds(1) / fps, .spinner) }
        if redraw.straddleRows != nil { repeatEvery(redraw.straddleInterval, .straddle) }
        if redraw.inkRows != nil { repeatEvery(.seconds(1) / redraw.inkFPS, .ink) }
        if redraw.altProgram != nil { repeatEvery(.seconds(1) / redraw.altFPS, .alternate) }
        if redraw.appendRate != nil { repeatEvery(redraw.appendInterval, .append) }
        if redraw.longLineRate != nil { repeatEvery(redraw.appendInterval, .longLine) }
        if let every = redraw.regionClearEvery { repeatEvery(every, .regionClear, skippingFirst: true) }
        if let every = redraw.pauseEvery { repeatEvery(every, .pause, skippingFirst: true) }
        repaintBusyPane(every: redraw.repaintEvery)
        runPipeline(every: redraw.pipelineEvery)
        if !server.replay.isEmpty { playReplay() }
    }

    /// The busy pane's full repaint, every `interval` until the connection ends; with no interval, never.
    private func repaintBusyPane(every interval: Duration?) {
        guard let interval else { return }
        Task {
            while !self.finished {
                try? await Task.sleep(for: interval)
                guard !self.finished else { return }
                let pane = self.server.busyPane
                await self.play(self.server.reprint(of: [pane]), reprinting: [pane])
            }
        }
    }

    /// The busy pane's pipeline dashboard (`SimulatedTmuxServer.pipelineRepaintParts`): a repaint at once, and
    /// another every `interval` until the connection ends, each in its parts `Redraw.pipelineGap` apart; with no
    /// interval, none.
    private func runPipeline(every interval: Duration?) {
        guard let interval else { return }
        Task {
            var count = 0
            while !self.finished {
                if let stall = self.server.redraw.pipelineStall {
                    DispatchQueue.main.async { Thread.sleep(forTimeInterval: stall / .seconds(1)) }
                    try? await Task.sleep(for: .milliseconds(2))
                }
                for (index, part) in self.server.pipelineRepaintParts(count).enumerated() {
                    if index > 0, let gap = self.server.redraw.pipelineGap { try? await Task.sleep(for: gap) }
                    self.yieldUnlessPaused(part)
                }
                count += 1
                try? await Task.sleep(for: interval)
            }
        }
    }

    /// Plays the recorded output (`SimulatedTmuxServer.replay`) into the busy pane with its timing, from the start
    /// again once it ends, until the connection does.
    private func playReplay() {
        let parts = server.replay
        Task {
            while !self.finished {
                let start = ContinuousClock.now
                for part in parts {
                    try? await Task.sleep(until: start + part.at, clock: .continuous)
                    guard !self.finished else { return }
                    self.yieldUnlessPaused("%output %\(self.server.busyPane) \(part.data)\n")
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// A redraw that repeats.
    private enum LiveRedraw {
        case stream, spinner, straddle, ink, alternate, append, longLine, regionClear, pause
    }

    /// Sends `redraw`'s next frame every `interval` until the connection ends. The streamed lines and the
    /// spinner wait while the busy pane reprints, as its program would.
    private func repeatEvery(_ interval: Duration, _ redraw: LiveRedraw, skippingFirst: Bool = false) {
        Task {
            var tick = 0
            if skippingFirst { try? await Task.sleep(for: interval) }
            while !self.finished {
                self.sendFrame(of: redraw, tick: tick)
                tick += 1
                try? await Task.sleep(for: interval)
            }
        }
    }

    /// `redraw`'s frame at `tick`. Only the straddling region and the pause go on while the busy pane reprints.
    private func sendFrame(of redraw: LiveRedraw, tick: Int) {
        switch redraw {
        case .straddle: yield(server.straddleFrame(tick))
        case .pause: pauseBusyPane()
        default:
            guard !reprinting.contains(server.busyPane) else { return }
            sendWaitingFrame(of: redraw, tick: tick)
        }
    }

    /// The frame at `tick` of a redraw that waits while the busy pane reprints.
    private func sendWaitingFrame(of redraw: LiveRedraw, tick: Int) {
        switch redraw {
        case .stream: yield(server.streamLine())
        case .spinner: yield(server.spinnerFrame(tick))
        case .ink: yieldUnlessPaused(server.inkFrame(tick))
        case .alternate: yieldUnlessPaused(server.alternateFrame(tick))
        case .append: yieldUnlessPaused(server.appendPart(tick))
        case .longLine: yieldUnlessPaused(server.longLinePart(tick))
        case .regionClear: yieldUnlessPaused(server.regionClear())
        case .straddle, .pause: break
        }
    }

    /// The windows take the size the client last sent, held until now, and the panes redraw for it.
    func takeClientSize() {
        let resizes = server.resizes
        yield(server.takeClientSize())
        if server.resizes != resizes { redrawAfterResize() }
    }

    /// The panes redraw for the windows' new size (`SimulatedTmuxServer.redrawAfterResize()`), unless they
    /// have not printed yet or the size changes again first.
    func redrawAfterResize() {
        resizeGeneration += 1
        let generation = resizeGeneration
        guard panesHavePrinted else { return }
        Task {
            try? await Task.sleep(for: self.server.redraw.redrawDelay)
            guard generation == self.resizeGeneration else { return }
            // Worked out now, so the lines streamed meanwhile are in it.
            var redraws = self.server.redrawAfterResize()
            guard !redraws.isEmpty else { return }
            redraws[0].0 = .zero
            let panes = Set(self.server.windows.flatMap(\.panes))
            await self.play(redraws, reprinting: panes, resizeGeneration: generation)
        }
    }

    /// Each pane tmux gave a new width draws its rulers (or Ink's box) again at it, `Redraw.widthRedrawDelay` later, as
    /// a TUI does once it has the size; a pane whose width changes again first draws only at the last.
    func redrawRulersForNewWidths() {
        guard let delay = server.redraw.widthRedrawDelay, var targets = rulerTargets else { return }
        for (pane, width) in server.paneWidths where targets[pane] != width {
            targets[pane] = width
            Task {
                try? await Task.sleep(for: delay)
                guard !self.finished, self.server.paneWidths[pane] == width else { return }
                self.server.rulerWidths?[pane] = width
                self.yield(self.server.rulerScreen(of: pane, width: width))
            }
        }
        rulerTargets = targets
    }

    /// Each pane on its alternate screen that tmux gave a new width repaints its whole screen at it, `Redraw.redrawDelay`
    /// later, as a full-screen program does on SIGWINCH (a zoomed window's pane a switch widens, say); a pane whose
    /// width changes again first repaints only at the last.
    func repaintAlternateScreensForNewWidths() {
        let widths = server.paneWidths
        for pane in server.alternatePanes {
            guard let width = widths[pane] else { continue }
            defer { alternateWidths[pane] = width }
            guard let previous = alternateWidths[pane], previous != width else { continue }
            Task {
                try? await Task.sleep(for: self.server.redraw.redrawDelay)
                let parts = self.server.alternateScreenParts(of: pane, width: width)
                // The program draws nothing else until its repaint is out, however the link splits it.
                self.reprinting.insert(pane)
                defer { self.reprinting.remove(pane) }
                for (index, part) in parts.enumerated() {
                    if index > 0, let gap = self.server.redraw.altChunks?.gap { try? await Task.sleep(for: gap) }
                    guard !self.finished, self.server.paneWidths[pane] == width,
                          self.server.alternatePanes.contains(pane)
                    else { return }
                    self.yield("%output %\(pane) " + part + "\n")
                }
            }
        }
    }

    /// Sends each of `parts` after the delay before it, with `panes` marked as reprinting until the last, and
    /// stops early when the connection ends or, for a resize's redraw, when the size changes again.
    private func play(
        _ parts: [(Duration, String)],
        reprinting panes: Set<UInt64>,
        resizeGeneration generation: Int? = nil
    ) async {
        reprinting.formUnion(panes)
        defer { reprinting.subtract(panes) }
        for (delay, text) in parts {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !finished, generation.map({ $0 == resizeGeneration }) ?? true else { return }
            if !text.isEmpty { yield(text) }
        }
    }
}
#endif
