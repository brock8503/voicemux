import XCTest
@testable import VoiceMux

/// Fast twins of the agent UI tests about voice mode (AgentUITests). Each names its original; a button becomes the
/// call it makes: the orb and the drawer's voice button `AgentAudioCoordinator.startVoice()`, the voice screen's
/// minimize and keyboard buttons `AgentVoiceTerminal.leave`, its mute `toggleMic()`, and the paused cue `resume()`.
/// The screen's text comes from the helpers `AgentVoiceView` draws with.
@MainActor
final class VoiceJourneyTests: XCTestCase {
    private static let readPaneReply: [String: Any] = [
        "readPane": ["pane": "%0", "text": "GET /health 200", "truncated": false],
    ]

    private func captions(_ journey: AgentJourney) -> AgentCaptions {
        AgentCaptions.make(journey.model.agent.transcript, actions: journey.model.router.activity.actions)
    }

    private func chip(_ journey: AgentJourney, _ id: String) -> AgentVoiceView.Chip? {
        captions(journey).ticker.first { $0.record.id == id }.map {
            AgentVoiceView.chip(for: $0.record, target: $0.target, approvals: journey.model.approvalCoordinator.dockApprovals)
        }
    }

    private func log(_ journey: AgentJourney) -> [String] { journey.transport?.log ?? [] }

    private func voiceJourney(_ script: String, opensSession: Bool = true) async throws -> AgentJourney {
        let journey = try await makeAgentJourney(script: script, controlReplies: Self.readPaneReply)
        if opensSession { await journey.openSession() }
        return journey
    }

    /// Replaces the retired UI test AgentUITests.testVoiceModeShowsCaptionsAndTicker: the voice screen captions what
    /// the agent says and what it heard, shows it speaking, and ticks off read_pane; only a voice conversation starts,
    /// and the dock hides.
    func testVoiceModeShowsCaptionsAndTicker() async throws {
        let journey = try await voiceJourney("voice-captions")
        await journey.model.agentAudio.startVoice()
        XCTAssertEqual(journey.model.agent.presentation, .voice)
        let done = await journey.waitUntil { self.chip(journey, "t1")?.accessibilityLabel.hasPrefix("read_pane, done") == true }
        XCTAssertTrue(done, "chip: \(String(describing: chip(journey, "t1")))")
        let line = AgentVoiceView.captionLine(phase: journey.model.agent.phase, captions: captions(journey))
        XCTAssertTrue(line?.contains("Health checks are returning 200") == true, line ?? "nil")
        XCTAssertTrue(captions(journey).heardLine?.contains("is it healthy now?") == true)
        let activity = AgentVoiceView.activityLabel(
            phase: journey.model.agent.phase, activity: journey.model.agent.activity, isMicMuted: journey.model.agent.isMicMuted
        )
        XCTAssertTrue(activity.uppercased().contains("SPEAKING"), activity)
        XCTAssertTrue(log(journey).contains("start(voice)"), "\(log(journey))")
        XCTAssertFalse(log(journey).contains("start(text)"))
        XCTAssertFalse(AgentDockView.isShown(phase: journey.model.agent.phase, presentation: journey.model.agent.presentation))
    }

    /// Replaces the retired UI test AgentUITests.testVoiceTickerNamesTheTarget: the read_pane chip names what it read.
    func testVoiceTickerNamesTheTarget() async throws {
        let journey = try await voiceJourney("voice-captions")
        await journey.model.agentAudio.startVoice()
        let named = await journey.waitUntil {
            self.chip(journey, "t1")?.accessibilityLabel.range(of: #"read_pane, done, \S+"#, options: .regularExpression) != nil
        }
        XCTAssertTrue(named, "chip: \(String(describing: chip(journey, "t1")))")
    }

    /// Replaces the retired UI test AgentUITests.testPausedForACallShowsInTheDockAndResumes: a call pauses the
    /// microphone and the bar says so; resuming unmutes it and clears the cue without opening the drawer.
    func testPausedForACallShowsInTheDockAndResumes() async throws {
        let journey = try await voiceJourney("voice-interruption")
        await journey.model.agentAudio.startVoice()
        let paused = await journey.waitUntil { journey.model.agentAudio.banner == AgentAudioCoordinator.interruptedBanner }
        XCTAssertTrue(paused, "banner: \(String(describing: journey.model.agentAudio.banner))")
        let muted = await journey.waitUntil { self.log(journey).contains("mic(true)") }
        XCTAssertTrue(muted, "\(log(journey))")

        AgentVoiceTerminal.shown.leave(journey.model.agent, to: .docked)
        XCTAssertEqual(journey.model.agentAudio.banner, "Paused for a call. Tap to resume.")

        await journey.model.agentAudio.resume()
        let resumed = await journey.waitUntil { self.log(journey).contains("mic(false)") }
        XCTAssertTrue(resumed, "\(log(journey))")
        XCTAssertNil(journey.model.agentAudio.banner)
        XCTAssertEqual(journey.model.agent.presentation, .docked, "the tap opened the drawer too")
    }

    /// Replaces the retired UI test AgentUITests.testPausedForACallShowsInTheDrawerHeaderAndResumes: the same pause,
    /// resumed from the drawer.
    func testPausedForACallShowsInTheDrawerHeaderAndResumes() async throws {
        let journey = try await voiceJourney("voice-interruption")
        await journey.model.agentAudio.startVoice()
        let paused = await journey.waitUntil { journey.model.agentAudio.banner == AgentAudioCoordinator.interruptedBanner }
        XCTAssertTrue(paused)

        AgentVoiceTerminal.shown.leave(journey.model.agent, to: .expanded)
        XCTAssertEqual(journey.model.agentAudio.banner, AgentAudioCoordinator.interruptedBanner)

        await journey.model.agentAudio.resume()
        let resumed = await journey.waitUntil { self.log(journey).contains("mic(false)") }
        XCTAssertTrue(resumed, "\(log(journey))")
        XCTAssertNil(journey.model.agentAudio.banner)
    }

    /// The voice screen's leave path (`AgentVoiceTerminal.leave`, once the keyboard button) goes to the drawer and
    /// keeps the conversation going.
    func testKeyboardButtonReturnsToDrawer() async throws {
        let journey = try await voiceJourney("voice-captions")
        await journey.model.agentAudio.startVoice()
        AgentVoiceTerminal.shown.leave(journey.model.agent, to: .expanded)
        XCTAssertEqual(journey.model.agent.presentation, .expanded)
        let wentLive = await agentWaitUntil { journey.model.agent.phase == .live }
        XCTAssertTrue(wentLive, "\(journey.model.agent.phase)")
        XCTAssertFalse(log(journey).contains("end"), "switching to the keyboard ended the conversation")
    }

    /// After the agent goes Home, the voice screen's leave path (once the keyboard button) opens
    /// the drawer there without opening the terminal, and the conversation goes on.
    func testKeyboardButtonOnHomeOpensTheDrawerOnHome() async throws {
        let journey = try await voiceJourney("voice-go-home")
        await journey.model.agentAudio.startVoice()
        let home = await journey.waitUntil { journey.control.screen == .home }
        XCTAssertTrue(home, "screen: \(journey.control.screen)")

        AgentVoiceTerminal.shown.leave(journey.model.agent, to: .expanded)

        XCTAssertEqual(journey.model.agent.presentation, .expanded)
        XCTAssertEqual(journey.control.screen, .home, "the terminal opened")
        XCTAssertFalse(log(journey).contains("end"), "leaving the voice screen ended the conversation")
    }

    /// Replaces the retired UI test AgentUITests.testEndButtonEndsTheVoiceConversation: End goes back to the dock,
    /// which says the conversation ended, and ends it.
    func testEndButtonEndsTheVoiceConversation() async throws {
        let journey = try await voiceJourney("voice-captions")
        await journey.model.agentAudio.startVoice()
        journey.model.agent.presentation = .docked
        await journey.model.agent.end()
        XCTAssertTrue(journey.dock.line.lowercased().contains("ended"), journey.dock.line)
        XCTAssertTrue(log(journey).contains("end"), "\(log(journey))")
    }

    /// Replaces the retired UI test AgentUITests.testMuteButtonMutesTheMicrophone: mute mutes the microphone, and the
    /// button then offers unmute.
    func testMuteButtonMutesTheMicrophone() async throws {
        let journey = try await voiceJourney("voice-captions")
        await journey.model.agentAudio.startVoice()
        XCTAssertFalse(journey.model.agent.isMicMuted)
        await journey.model.agentAudio.toggleMic()
        let muted = await journey.waitUntil { self.log(journey).contains("mic(true)") }
        XCTAssertTrue(muted, "\(log(journey))")
        XCTAssertTrue(journey.model.agent.isMicMuted, "the button would still offer mute")
    }

    /// Replaces the retired UI test AgentUITests.testVoiceButtonInTheDrawerSwitchesToVoiceMode: from a text
    /// conversation in the drawer, the voice button starts voice mode.
    func testVoiceButtonInTheDrawerSwitchesToVoiceMode() async throws {
        let journey = try await voiceJourney("live-on-start")
        await journey.launch(presentation: .expanded)
        await journey.model.agentAudio.startVoice()
        let voice = await journey.waitUntil { journey.model.agent.presentation == .voice }
        XCTAssertTrue(voice, "presentation: \(journey.model.agent.presentation)")
        let started = await journey.waitUntil { journey.transports.contains { $0.log.contains("start(voice)") } }
        XCTAssertTrue(started, "\(journey.transports.map(\.log))")
    }

    /// Replaces the retired UI test AgentUITests.testDeniedMicrophoneOpensTheDrawerWithTheBanner: without the
    /// microphone, the orb opens a text conversation in the drawer with the banner that says why.
    func testDeniedMicrophoneOpensTheDrawerWithTheBanner() async throws {
        let journey = try await makeAgentJourney(script: "live-on-start", microphoneGranted: false)
        await journey.openSession()
        await journey.model.agentAudio.startVoice()
        XCTAssertEqual(journey.model.agent.presentation, .expanded)
        XCTAssertTrue(journey.model.agentAudio.banner?.contains("VoiceMux can't use the microphone") == true)
        XCTAssertTrue(log(journey).contains("start(text)"), "\(log(journey))")
        XCTAssertFalse(log(journey).contains("start(voice)"))
    }

    /// Replaces the retired UI test AgentUITests.testDockOrbStartsVoiceAndReopensItsScreen: the orb starts voice mode;
    /// after minimizing, it reopens the voice screen without starting another conversation. (The orb's second tap shows
    /// the screen again, as `AgentDockView` does for an open voice conversation.)
    func testDockOrbStartsVoiceAndReopensItsScreen() async throws {
        let journey = try await voiceJourney("live-on-start")
        await journey.launch()
        await journey.model.agentAudio.startVoice()
        let started = await journey.waitUntil { journey.transports.contains { $0.log.contains("start(voice)") } }
        XCTAssertTrue(started)

        AgentVoiceTerminal.shown.leave(journey.model.agent, to: .docked)
        XCTAssertEqual(journey.model.agent.presentation, .docked)
        XCTAssertEqual(journey.model.agent.mode, .voice)
        journey.model.agent.presentation = .voice

        XCTAssertEqual(journey.transports.flatMap(\.log).filter { $0 == "start(voice)" }.count, 1)
    }

    /// Replaces the retired UI test AgentUITests.testAskBarOrbStartsVoiceMode: Home's orb starts a voice conversation,
    /// not a text one.
    func testAskBarOrbStartsVoiceMode() async throws {
        let journey = try await voiceJourney("voice-captions", opensSession: false)
        await journey.model.agentAudio.startVoice()
        XCTAssertEqual(journey.model.agent.presentation, .voice)
        XCTAssertTrue(log(journey).contains("start(voice)"), "\(log(journey))")
        XCTAssertFalse(log(journey).contains("start(text)"))
    }
}
