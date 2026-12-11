#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// The simulated transport's redraws: the timed and live ones its server's `Redraw` asks for, and replays.
extension SimulatedTmuxControlTransport {
    /// The one-off redraws `SimulatedTmuxServer.Redraw` times from the attach: the busy pane's full clear, its
    /// switch to the alternate screen, and the wider second client.
    func scheduleTimedRedraws() {
        let redraw = server.redraw
        if redraw.widthRedrawDelay != nil {
            Task {
                // Once the client has a terminal for each pane, as the scrollback's output waits for.
                try? await Task.sleep(for: .seconds(2))
                guard !self.finished else { return }
                let widths = self.server.paneWidths
                self.server.rulerWidths = widths
                self.rulerTargets = widths
                let screens = widths.sorted { $0.key < $1.key }.map { pane, width in
                    self.server.rulerScreen(of: pane, width: width)
                }
                self.yield(screens.joined())
            }
        }
        if let clearAfter = redraw.clearAfter {
            Task {
                try? await Task.sleep(for: clearAfter)
                let pane = self.server.busyPane
                await self.play(self.server.reprint(of: [pane]), reprinting: [pane])
            }
        }
        if let alternateAfter = redraw.alternateAfter {
            Task {
                try? await Task.sleep(for: alternateAfter)
                guard !self.finished else { return }
                self.yield(self.server.enterAlternateScreen())
            }
        }
        if let alternateExitAfter = redraw.alternateExitAfter {
            Task {
                try? await Task.sleep(for: alternateExitAfter)
                guard !self.finished else { return }
                let exit = self.server.leaveAlternateScreen()
                if !exit.isEmpty { self.yield(exit) }
            }
        }
        if let wideClientAfter = redraw.wideClientAfter {
            Task {
                try? await Task.sleep(for: wideClientAfter)
                guard !self.finished else { return }
                let resizes = self.server.resizes
                self.yield(self.server.attachWideClient())
                if self.server.resizes != resizes { self.redrawAfterResize() }
            }
        }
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
        if !server.replay.isEmpty { playReplay() }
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
                let waits = self.reprinting.contains(self.server.busyPane)
                switch redraw {
                case .stream where !waits: self.yield(self.server.streamLine())
                case .spinner where !waits: self.yield(self.server.spinnerFrame(tick))
                case .straddle: self.yield(self.server.straddleFrame(tick))
                case .ink where !waits: self.yieldUnlessPaused(self.server.inkFrame(tick))
                case .alternate where !waits: self.yieldUnlessPaused(self.server.alternateFrame(tick))
                case .append where !waits: self.yieldUnlessPaused(self.server.appendPart(tick))
                case .longLine where !waits: self.yieldUnlessPaused(self.server.longLinePart(tick))
                case .regionClear where !waits: self.yieldUnlessPaused(self.server.regionClear())
                case .pause: self.pauseBusyPane()
                default: break
                }
                tick += 1
                try? await Task.sleep(for: interval)
            }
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
