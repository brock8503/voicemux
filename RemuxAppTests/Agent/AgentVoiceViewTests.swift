import XCTest
@testable import Remux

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

    func testWithoutATerminalAChipThatNeedsApprovalSaysToOpenItAndCantBeTapped() {
        let none = AgentDockSummary.Approvals()
        let chip = AgentVoiceView.chip(for: record(.awaitingApproval), approvals: none, canReview: false)
        XCTAssertEqual(chip.text, "Open the terminal to review")
        XCTAssertEqual(chip.accessibilityLabel, "run_command, needs approval. Open the terminal to review")
        XCTAssertTrue(chip.needsApproval)
        XCTAssertFalse(chip.isReviewable)

        XCTAssertTrue(AgentVoiceView.chip(for: record(.awaitingApproval), approvals: none).isReviewable)
        XCTAssertFalse(AgentVoiceView.chip(for: record(.done), approvals: none).isReviewable)
        XCTAssertEqual(
            AgentVoiceView.chip(for: record(.done), approvals: none, canReview: false).text, "run_command \u{2713}"
        )
    }

    // MARK: Leaving for the terminal

    func testExitOverATerminalHomeWithOneAndHomeWithout() {
        XCTAssertEqual(AgentVoiceTerminal.shown.exit, .inPlace)
        XCTAssertEqual(AgentVoiceTerminal(isShown: false, open: {}).exit, .openingTerminal)
        XCTAssertEqual(AgentVoiceTerminal(isShown: false, open: nil).exit, .unavailable)
        XCTAssertTrue(AgentVoiceTerminal.shown.canLeave)
        XCTAssertTrue(AgentVoiceTerminal(isShown: false, open: {}).canLeave)
        XCTAssertFalse(AgentVoiceTerminal(isShown: false, open: nil).canLeave)
    }

    @MainActor func testOverATerminalLeavingOnlyChangesThePresentation() {
        let (session, _) = makeSession(script: .liveOnStart)
        session.presentation = .voice

        AgentVoiceTerminal.shown.leave(session, to: .expanded, reviewing: "t1")

        XCTAssertEqual(session.presentation, .expanded)
        XCTAssertEqual(session.reviewTargetID, "t1")
    }

    @MainActor func testOnHomeLeavingOpensTheTerminalFirst() {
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

    @MainActor func testOnHomeTheReviewChipOpensTheTerminalThenTheDrawerAtTheCard() {
        let (session, _) = makeSession(script: .liveOnStart)
        session.presentation = .voice
        var opened = 0
        let terminal = AgentVoiceTerminal(isShown: false, open: { opened += 1 })

        terminal.leave(session, to: .expanded, reviewing: "t1")

        XCTAssertEqual(opened, 1)
        XCTAssertEqual(session.presentation, .expanded)
        XCTAssertEqual(session.reviewTargetID, "t1")
    }

    @MainActor func testOnHomeWithoutATerminalLeavingDoesNothing() {
        let (session, _) = makeSession(script: .liveOnStart)
        session.presentation = .voice

        AgentVoiceTerminal(isShown: false, open: nil).leave(session, to: .expanded, reviewing: "t1")

        XCTAssertEqual(session.presentation, .voice, "the voice screen went with nothing to go to")
        XCTAssertNil(session.reviewTargetID)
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
}
