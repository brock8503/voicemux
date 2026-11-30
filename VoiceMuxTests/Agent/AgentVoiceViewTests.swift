import XCTest
@testable import VoiceMux

final class AgentVoiceViewTests: XCTestCase {
    private func record(_ status: AgentToolStatus, id: String = "t1") -> AgentToolRecord {
        AgentToolRecord(id: id, name: "run_command", summary: "", status: status)
    }

    func testTickerChipsMarkEachStatus() {
        let none = AgentDockSummary.Approvals()
        XCTAssertEqual(AgentVoiceView.chip(for: record(.done), approvals: none).text, "run_command \u{2713}")
        XCTAssertEqual(AgentVoiceView.chip(for: record(.running), approvals: none).text, "run_command \u{2026}")
        XCTAssertEqual(AgentVoiceView.chip(for: record(.failed("x")), approvals: none).accessibilityLabel, "run_command, failed")
        XCTAssertEqual(AgentVoiceView.chip(for: record(.denied), approvals: none).accessibilityLabel, "run_command, denied")

        let waiting = AgentVoiceView.chip(for: record(.awaitingApproval), approvals: none)
        XCTAssertEqual(waiting.text, "run_command !")
        XCTAssertEqual(waiting.accessibilityLabel, "run_command, needs approval")
        XCTAssertTrue(waiting.needsApproval)
    }

    func testAnApprovedCallThatRunsIsNoLongerWaiting() {
        let chip = AgentVoiceView.chip(
            for: record(.awaitingApproval), approvals: AgentDockSummary.Approvals(running: ["t1"])
        )
        XCTAssertEqual(chip.text, "run_command \u{2026}")
        XCTAssertFalse(chip.needsApproval)
    }

    func testAChipThatNeedsApprovalCanBeTappedToReviewIt() {
        let none = AgentDockSummary.Approvals()
        XCTAssertTrue(AgentVoiceView.chip(for: record(.awaitingApproval), approvals: none).isReviewable)
        XCTAssertFalse(AgentVoiceView.chip(for: record(.done), approvals: none).isReviewable)
    }

    func testTickerChipsNameTheirTarget() {
        let none = AgentDockSummary.Approvals()
        let chip = AgentVoiceView.chip(for: record(.done), target: "2:server", approvals: none)
        XCTAssertEqual(chip.text, "run_command \u{00B7} 2:server \u{2713}")
        XCTAssertEqual(chip.accessibilityLabel, "run_command, done, 2:server")
        XCTAssertEqual(
            AgentVoiceView.chip(for: record(.awaitingApproval), target: "2:server", approvals: none).text,
            "run_command \u{00B7} 2:server !"
        )
    }

    // MARK: Orb

    func testOrbRunsFromALightTintDownToTheAccent() {
        let theme = TerminalTheme.dracula
        let stops = AgentOrb.gradientStops(theme: theme)
        let accent = AgentAccent.uiColor(.fill, theme: theme)
        XCTAssertEqual(stops.count, 2)
        XCTAssertEqual(stops[1], accent)
        XCTAssertGreaterThan(AgentCaptionInk.relativeLuminance(stops[0]), AgentCaptionInk.relativeLuminance(accent))
        XCTAssertEqual(AgentOrb.barInk(theme: theme), UIColor(voicemuxHex: theme.terminalBackgroundHex))
    }

    func testTheBarsJumpApartLikeAnEQWithAudio() {
        let loud = AgentOrb.barHeights(level: 1, history: Array(repeating: 1, count: 7), time: 0)
        XCTAssertEqual(loud.count, 3)
        XCTAssertGreaterThan(loud[1], loud[2])
        XCTAssertGreaterThan(loud[2], loud[0])
        XCTAssertLessThan(loud.max()!, 0.7, "the tall bar left the disc")
        // Only the newest level is loud: the middle bar jumps, its neighbours still read older, quiet levels.
        let onset = AgentOrb.barHeights(level: 1, history: [0, 0, 0, 0, 0, 0, 1], time: 0)
        XCTAssertEqual(onset[1], loud[1], accuracy: 0.0001)
        XCTAssertLessThan(onset[0], loud[0])
        XCTAssertLessThan(onset[2], loud[2])
        // Audio flowing ignores the clock.
        XCTAssertEqual(AgentOrb.barHeights(level: 1, history: [1, 1, 1], time: 0.7), loud)
    }

    func testTheBarsBreatheWhileWaitingForAudio() {
        let silence = Array(repeating: Float(0), count: 7)
        let a = AgentOrb.barHeights(level: 0, history: silence, time: 0)
        let b = AgentOrb.barHeights(level: 0, history: silence, time: AgentOrb.breathPeriod / 2)
        XCTAssertNotEqual(a, b, "the waiting bars are still")
        let again = AgentOrb.barHeights(level: 0, history: silence, time: AgentOrb.breathPeriod)
        for (x, y) in zip(a, again) { XCTAssertEqual(x, y, accuracy: 0.0001, "the breath doesn't repeat") }
        XCTAssertGreaterThan(a.min()!, 0)
        XCTAssertNotEqual(a[0] / AgentOrb.barShape[0], a[1] / AgentOrb.barShape[1], "the bars breathe in step")
        let held = AgentOrb.barHeights(level: 0, history: silence, time: 0, breathes: false)
        XCTAssertEqual(held, AgentOrb.barHeights(level: 0, history: silence, time: 0.5, breathes: false))
    }

    @MainActor func testTheMeterTakesTheLouderOfTheAgentAndTheMicAndStepsItsHistory() {
        var time = ContinuousClock.now
        let meter = AgentAudioLevel(now: { time })
        meter.record(agent: 0.2)
        meter.record(mic: 0.7)
        XCTAssertEqual(meter.level, 0.7)
        XCTAssertEqual(meter.history.last, 0.2, "a level within one step joined the history")
        time += .milliseconds(100)
        meter.record(mic: 0.1)
        XCTAssertEqual(meter.level, 0.2, "the agent's voice is louder now")
        XCTAssertEqual(meter.history.suffix(2), [0.2, 0.2])
        XCTAssertEqual(meter.history.count, AgentAudioLevel.historyLength)
        meter.reset()
        XCTAssertEqual(meter.level, 0)
        XCTAssertEqual(Set(meter.history), [0])
    }

    // MARK: Orb pulse

    func testOrbPulsesByScaleOrByOpacityUnderReduceMotion() {
        XCTAssertEqual(AgentOrb.pulse(pulsing: false, reduceMotion: false), AgentOrb.Pulse(scale: 1, opacity: 1))
        XCTAssertEqual(AgentOrb.pulse(pulsing: false, reduceMotion: true), AgentOrb.Pulse(scale: 1, opacity: 1))
        let scaled = AgentOrb.pulse(pulsing: true, reduceMotion: false)
        XCTAssertGreaterThan(scaled.scale, 1)
        XCTAssertEqual(scaled.opacity, 1)
        let blipped = AgentOrb.pulse(pulsing: true, reduceMotion: true)
        XCTAssertEqual(blipped.scale, 1, "Reduce Motion scaled the orb")
        XCTAssertLessThan(blipped.opacity, 1)
    }

    /// The orb pulses once per action that begins: a new key each time one starts, none for an end.
    @MainActor func testOrbPulseKeyChangesOnlyWhenAnActionBegins() {
        let tracker = AgentActivityTracker()
        XCTAssertNil(AgentOrb.pulseKey(tracker.actions))
        let target = AgentActionTarget(server: nil, session: "s", window: nil, pane: nil, paneCommand: nil, panePath: nil)
        tracker.begin(callID: "a", tool: "read_pane", verb: "reading", target: target)
        let first = AgentOrb.pulseKey(tracker.actions)
        XCTAssertNotNil(first)
        tracker.end(callID: "a", succeeded: true)
        XCTAssertEqual(AgentOrb.pulseKey(tracker.actions), first, "an end pulsed the orb")
        tracker.begin(callID: "b", tool: "read_pane", verb: "reading", target: target)
        XCTAssertNotEqual(AgentOrb.pulseKey(tracker.actions), first)
        let second = AgentOrb.pulseKey(tracker.actions)
        tracker.begin(callID: "b", tool: "read_pane", verb: "reading", target: target)
        XCTAssertNotEqual(AgentOrb.pulseKey(tracker.actions), second, "a restarted call didn't pulse")
    }

    // MARK: Leaving for the terminal

    func testExitIsInPlaceWhereverTheDrawerIsHosted() {
        XCTAssertEqual(AgentVoiceTerminal.shown.exit, .inPlace, "over a terminal or on Home")
        XCTAssertEqual(AgentVoiceTerminal(isShown: true, open: {}).exit, .inPlace, "Home with a terminal kept behind")
        XCTAssertEqual(AgentVoiceTerminal(isShown: false, open: {}).exit, .openingTerminal)
        XCTAssertEqual(AgentVoiceTerminal(isShown: false, open: nil).exit, .inPlace)
    }

    @MainActor func testOverATerminalLeavingOnlyChangesThePresentation() {
        let (session, _) = makeSession(script: .liveOnStart)
        session.presentation = .voice

        AgentVoiceTerminal.shown.leave(session, to: .expanded, reviewing: "t1")

        XCTAssertEqual(session.presentation, .expanded)
        XCTAssertEqual(session.reviewTargetID, "t1")
    }

    @MainActor func testOnHomeLeavingStaysOnHome() {
        for target in [AgentPresentation.expanded, .docked] {
            let (session, _) = makeSession(script: .liveOnStart)
            session.presentation = .voice
            var opened = 0
            // Home hosts the drawer, so a terminal kept behind it stays where it is.
            let home = AgentVoiceTerminal(isShown: true, open: { opened += 1 })

            home.leave(session, to: target)

            XCTAssertEqual(opened, 0, "a terminal opened")
            XCTAssertEqual(session.presentation, target)
        }
    }

    @MainActor func testWithNothingHostingTheDrawerLeavingOpensTheTerminalFirst() {
        for target in [AgentPresentation.expanded, .docked] {
            let (session, _) = makeSession(script: .liveOnStart)
            session.presentation = .voice
            var presentationWhenOpened: [AgentPresentation] = []
            let terminal = AgentVoiceTerminal(isShown: false, open: { presentationWhenOpened.append(session.presentation) })

            terminal.leave(session, to: target)

            XCTAssertEqual(presentationWhenOpened, [.voice], "the terminal opens once, before the presentation changes")
            XCTAssertEqual(session.presentation, target)
        }
    }

    @MainActor func testWithNothingHostingTheDrawerTheReviewChipOpensTheTerminalThenTheDrawerAtTheCard() {
        let (session, _) = makeSession(script: .liveOnStart)
        session.presentation = .voice
        var opened = 0
        let terminal = AgentVoiceTerminal(isShown: false, open: { opened += 1 })

        terminal.leave(session, to: .expanded, reviewing: "t1")

        XCTAssertEqual(opened, 1)
        XCTAssertEqual(session.presentation, .expanded)
        XCTAssertEqual(session.reviewTargetID, "t1")
    }

    @MainActor func testWithNothingHostingTheDrawerAndNoTerminalLeavingStillChangesThePresentation() {
        let (session, _) = makeSession(script: .liveOnStart)
        session.presentation = .voice

        AgentVoiceTerminal(isShown: false, open: nil).leave(session, to: .expanded, reviewing: "t1")

        XCTAssertEqual(session.presentation, .expanded, "the drawer comes up once something hosts it")
        XCTAssertEqual(session.reviewTargetID, "t1")
    }

    func testActivityLabel() {
        XCTAssertEqual(AgentVoiceView.activityLabel(phase: .live, activity: .speaking, isMicMuted: false), "SPEAKING")
        XCTAssertEqual(AgentVoiceView.activityLabel(phase: .live, activity: .thinking, isMicMuted: false), "THINKING")
        XCTAssertEqual(AgentVoiceView.activityLabel(phase: .live, activity: .listening, isMicMuted: false), "LISTENING")
        XCTAssertEqual(AgentVoiceView.activityLabel(phase: .live, activity: .listening, isMicMuted: true), "MUTED")
        XCTAssertEqual(AgentVoiceView.activityLabel(phase: .connecting, activity: .listening, isMicMuted: false), "CONNECTING")
        XCTAssertEqual(AgentVoiceView.activityLabel(phase: .ended(reason: nil), activity: .speaking, isMicMuted: false), "ENDED")
        XCTAssertEqual(AgentVoiceView.activityLabel(phase: .failed(message: "x"), activity: .speaking, isMicMuted: false), "DISCONNECTED")
    }

    func testCaptionLineQuotesTheAgentOrSaysWhyItStopped() {
        let captions = AgentCaptions.make([.agent(id: "a", text: "All good.", isFinal: true)])
        XCTAssertEqual(AgentVoiceView.captionLine(phase: .live, captions: captions), "\u{201C}All good.\u{201D}")
        XCTAssertEqual(AgentVoiceView.captionLine(phase: .ended(reason: nil), captions: captions), "\u{201C}All good.\u{201D}")
        XCTAssertEqual(AgentVoiceView.captionLine(phase: .ended(reason: "App went away"), captions: captions), "App went away")
        XCTAssertEqual(AgentVoiceView.captionLine(phase: .failed(message: "No network"), captions: captions), "No network")
        XCTAssertNil(AgentVoiceView.captionLine(phase: .live, captions: AgentCaptions.make([])))
    }

    func testContextLineNamesTheSessionAndWindow() {
        XCTAssertEqual(
            AgentVoiceView.contextLine(AgentContextSnapshot(screen: "terminal", server: "mac", session: "init", window: "2:server")),
            "init \u{00B7} 2:server"
        )
        XCTAssertEqual(AgentVoiceView.contextLine(AgentContextSnapshot(screen: "home")), "home")
    }

    /// The context names the window as tmux names it (`window.name`), never by its id; an unnamed one is left out.
    func testContextLineNeverShowsAnEmptyWindow() {
        XCTAssertEqual(
            AgentVoiceView.contextLine(AgentContextSnapshot(screen: "terminal", server: "mac", session: "init", window: "")),
            "init"
        )
    }
}
