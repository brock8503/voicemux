import AVFAudio
import XCTest
@testable import VoiceMux

@MainActor final class AgentAudioCoordinatorTests: XCTestCase {
    /// What the fakes did, in order, across all of them.
    @MainActor final class CallLog {
        private(set) var entries: [String] = []
        func append(_ entry: String) { entries.append(entry) }
    }

    @MainActor final class FakeDictation: AgentDictationControlling {
        var isDictating: Bool
        var isDictationBlocked = false
        let log: CallLog

        init(isDictating: Bool = false, log: CallLog) {
            self.isDictating = isDictating
            self.log = log
        }

        /// Holds the teardown until opened, as a capture session that takes a while to deactivate.
        var teardownGate: AgentTestGate?
        /// What dictation has put in the draft; finishing keeps it.
        var draft = ""

        func finishDictation() async {
            log.append("finishDictation")
            await teardownGate?.wait()
            isDictating = false
            log.append("teardown")
        }

        /// Whether stopping lets a hung finish return at once. When false, the teardown that follows the stop
        /// waits for the test to open `teardownGate`, as a capture session slow to deactivate.
        var stopReleasesTeardown = true

        /// Stops at once, keeping the draft, and lets a hung finish return, as the composer does.
        func stopDictationImmediately() {
            log.append("stopDictationImmediately")
            isDictating = false
            if stopReleasesTeardown { teardownGate?.open() }
        }
    }

    @MainActor final class FakePermission: AgentMicrophonePermission {
        let granted: Bool
        let log: CallLog

        init(granted: Bool, log: CallLog) {
            self.granted = granted
            self.log = log
        }

        func request() async -> Bool {
            log.append("permission")
            return granted
        }
    }

    private struct Harness {
        let coordinator: AgentAudioCoordinator
        let session: AgentSession
        let transport: ScriptedAgentTransport
        let dictation: FakeDictation
        let notifications: NotificationCenter
        let log: CallLog
    }

    private func makeHarness(
        isDictating: Bool = false,
        granted: Bool = true,
        sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) -> Harness {
        let log = CallLog()
        let (session, transport) = makeSession(script: .liveOnStart)
        transport.beforeStart = { log.append("start") }
        let dictation = FakeDictation(isDictating: isDictating, log: log)
        let notifications = NotificationCenter()
        let coordinator = AgentAudioCoordinator(
            session: session,
            dictation: dictation,
            permission: FakePermission(granted: granted, log: log),
            notificationCenter: notifications,
            activateAudioSession: { log.append("activateAudioSession") },
            sleep: sleep
        )
        return Harness(
            coordinator: coordinator, session: session, transport: transport,
            dictation: dictation, notifications: notifications, log: log
        )
    }

    private func postInterruption(
        _ type: AVAudioSession.InterruptionType,
        on center: NotificationCenter
    ) {
        let userInfo: [AnyHashable: Any] = [AVAudioSessionInterruptionTypeKey: type.rawValue]
        center.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: userInfo)
    }

    func testVoiceStartFinishesDictationFirst() async {
        let harness = makeHarness(isDictating: true)

        await harness.coordinator.startVoice()
        let live = await agentWaitUntil { harness.session.phase == .live }

        XCTAssertEqual(harness.log.entries, ["finishDictation", "teardown", "permission", "start"])
        XCTAssertEqual(harness.transport.log.first, "start(voice)")
        XCTAssertEqual(harness.session.mode, .voice)
        XCTAssertTrue(live)
    }

    func testVoiceStartWithoutDictationDoesNotFinishIt() async {
        let harness = makeHarness(isDictating: false)

        await harness.coordinator.startVoice()

        XCTAssertEqual(harness.log.entries, ["permission", "start"])
    }

    func testVoiceStartWaitsForTheDictationTeardown() async {
        let harness = makeHarness(isDictating: true)
        let gate = AgentTestGate()
        harness.dictation.teardownGate = gate

        let start = Task { await harness.coordinator.startVoice() }
        let reached = await gate.reached()
        XCTAssertTrue(reached)
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(harness.log.entries, ["finishDictation"], "nothing starts before the microphone is let go")
        XCTAssertEqual(harness.transport.startCount, 0)

        gate.open()
        await start.value

        XCTAssertEqual(harness.log.entries, ["finishDictation", "teardown", "permission", "start"])
        XCTAssertEqual(harness.session.mode, .voice)
    }

    func testAHungDictationFinishIsCutOffAfterTwoSecondsAndVoiceStillStarts() async {
        var waits: [Duration] = []
        let harness = makeHarness(isDictating: true, sleep: { waits.append($0) })
        harness.dictation.teardownGate = AgentTestGate()

        await harness.coordinator.startVoice()

        XCTAssertEqual(waits, [.seconds(2)])
        let entries = harness.log.entries
        let stop = try? XCTUnwrap(entries.firstIndex(of: "stopDictationImmediately"), "\(entries)")
        let permission = try? XCTUnwrap(entries.firstIndex(of: "permission"), "\(entries)")
        XCTAssertEqual(entries.first, "finishDictation")
        XCTAssertLessThan(stop ?? .max, permission ?? .min, "voice starts only once dictation is stopped: \(entries)")
        XCTAssertEqual(entries.last, "start")
        XCTAssertEqual(harness.transport.log.first, "start(voice)")
        XCTAssertEqual(harness.session.presentation, .voice)
    }

    func testTheCapWaitsForTheDictationTeardownBeforeVoiceStarts() async {
        let harness = makeHarness(isDictating: true, sleep: { _ in })
        let gate = AgentTestGate()
        harness.dictation.teardownGate = gate
        harness.dictation.stopReleasesTeardown = false

        let start = Task { await harness.coordinator.startVoice() }
        let stopped = await agentWaitUntil { harness.log.entries.contains("stopDictationImmediately") }
        XCTAssertTrue(stopped)
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(
            harness.log.entries, ["finishDictation", "stopDictationImmediately"],
            "voice waits for the capture to tear down after the cap"
        )
        XCTAssertEqual(harness.transport.startCount, 0)

        gate.open()
        await start.value

        XCTAssertEqual(
            harness.log.entries, ["finishDictation", "stopDictationImmediately", "teardown", "permission", "start"]
        )
    }

    func testADictationFinishInTimeIsNotCutOff() async {
        let harness = makeHarness(isDictating: true)

        await harness.coordinator.startVoice()

        XCTAssertFalse(harness.log.entries.contains("stopDictationImmediately"), "\(harness.log.entries)")
    }

    func testAHungFinishOfTheComposersDictationKeepsWhatWasHeard() async {
        let composer = GhosttyComposerModel(
            dictationController: GhosttyComposerDictationController(
                backend: HungFinishDictationBackend(hypothesis: "list the"),
                authorizationClient: .debugAuthorized
            )
        )
        composer.draft = "Please"
        composer.startDictation()
        let heard = await agentWaitUntil { composer.draft == "Please list the" }
        XCTAssertTrue(heard, composer.draft)
        let (session, transport) = makeSession(script: .liveOnStart)
        let coordinator = AgentAudioCoordinator(
            session: session, dictation: composer,
            permission: FixedAgentMicrophonePermission(granted: true), notificationCenter: NotificationCenter(),
            sleep: { _ in }
        )

        await coordinator.startVoice()

        XCTAssertFalse(composer.isDictating)
        XCTAssertEqual(composer.draft, "Please list the")
        XCTAssertEqual(transport.log.first, "start(voice)")
    }

    func testVoiceStartPresentsTheVoiceScreenBeforeTheConversationConnects() async {
        let harness = makeHarness()
        var presentationAtStart: AgentPresentation?
        harness.transport.beforeStart = { presentationAtStart = harness.session.presentation }

        await harness.coordinator.startVoice()

        XCTAssertEqual(presentationAtStart, .voice)
        XCTAssertEqual(harness.session.presentation, .voice)
    }

    func testStartingVoiceAgainBringsBackTheVoiceScreen() async {
        let harness = makeHarness()
        await harness.coordinator.startVoice()
        harness.session.presentation = .expanded

        await harness.coordinator.startVoice()

        XCTAssertEqual(harness.session.presentation, .voice)
        XCTAssertEqual(harness.transport.startCount, 1, "the live conversation carries on")
    }

    func testPermissionDeniedOpensTheDrawerWithTheBanner() async {
        let harness = makeHarness(granted: false)

        await harness.coordinator.startVoice()

        XCTAssertEqual(harness.session.presentation, .expanded)
    }

    func testDismissingTheBannerClearsIt() async {
        let harness = makeHarness(granted: false)
        await harness.coordinator.startVoice()

        harness.coordinator.dismissBanner()

        XCTAssertNil(harness.coordinator.banner)
    }

#if DEBUG
    func testVoiceStartKeepsTheDictatedWordsInTheDraft() async {
        let composer = GhosttyComposerModel(
            dictationController: GhosttyComposerDictationController(
                backend: GhosttyDebugComposerDictationBackend(
                    configuration: GhosttyDebugComposerDictationConfiguration(transcript: "list the panes")
                ),
                authorizationClient: .debugAuthorized
            )
        )
        composer.draft = "Please"
        composer.startDictation()
        let recording = await agentWaitUntil { composer.dictationController.phase == .recording }
        XCTAssertTrue(recording)
        let (session, transport) = makeSession(script: .liveOnStart)
        let coordinator = AgentAudioCoordinator(
            session: session, dictation: composer,
            permission: FixedAgentMicrophonePermission(granted: true), notificationCenter: NotificationCenter()
        )

        await coordinator.startVoice()

        XCTAssertFalse(composer.isDictating)
        XCTAssertEqual(composer.draft, "Please list the panes")
        XCTAssertEqual(transport.log.first, "start(voice)")
        XCTAssertTrue(composer.isDictationBlocked)
    }
#endif

    func testDictationBlockedWhileVoiceLiveAndUnblockedAfter() async {
        let harness = makeHarness()
        XCTAssertFalse(harness.dictation.isDictationBlocked)

        await harness.coordinator.startVoice()
        let wentLive = await agentWaitUntil { harness.session.phase == .live }
        XCTAssertTrue(wentLive, "\(harness.session.phase)")
        XCTAssertTrue(harness.dictation.isDictationBlocked)

        await harness.session.end(reason: "Done")
        let unblocked = await agentWaitUntil { !harness.dictation.isDictationBlocked }
        XCTAssertTrue(unblocked, "dictation stays blocked after the voice conversation ended")
    }

    func testDictationUnblockedWhenTheVoiceConversationFails() async {
        let log = CallLog()
        let session = AgentSession(
            transportFactory: { throw AgentConfigurationError.missingAgent },
            contextProvider: { [:] }
        )
        let dictation = FakeDictation(log: log)
        let coordinator = AgentAudioCoordinator(
            session: session, dictation: dictation,
            permission: FakePermission(granted: true, log: log), notificationCenter: NotificationCenter()
        )

        await coordinator.startVoice()

        XCTAssertEqual(session.phase, .failed(message: AgentConfigurationError.missingAgent.localizedDescription))
        let unblocked = await agentWaitUntil { !dictation.isDictationBlocked }
        XCTAssertTrue(unblocked)
    }

    /// With no agent set up, voice says so without asking for the microphone, and leaves dictation alone.
    func testVoiceWithNoAgentSaysSoBeforeAskingForTheMicrophone() async {
        let log = CallLog()
        let session = AgentSession(
            transportFactory: { throw AgentConfigurationError.missingAgent },
            contextProvider: { [:] }
        )
        let dictation = FakeDictation(log: log)
        let coordinator = AgentAudioCoordinator(
            session: session, dictation: dictation,
            permission: FakePermission(granted: true, log: log), notificationCenter: NotificationCenter()
        )
        coordinator.isAgentSetUp = { false }

        await coordinator.startVoice()

        XCTAssertEqual(session.phase, .failed(message: "Set up the agent in Settings first."))
        XCTAssertFalse(log.entries.contains("permission"), "asked for the microphone with no agent set up")
        XCTAssertFalse(dictation.isDictationBlocked)
        XCTAssertNil(coordinator.banner)
    }

    func testTextConversationDoesNotBlockDictation() async {
        let harness = makeHarness()

        await harness.session.launch(mode: .text)

        let wentLive = await agentWaitUntil { harness.session.phase == .live }
        XCTAssertTrue(wentLive, "\(harness.session.phase)")
        XCTAssertFalse(harness.dictation.isDictationBlocked)
    }

    func testInterruptionMutesAndResumes() async {
        let harness = makeHarness()
        await harness.coordinator.startVoice()

        postInterruption(.began, on: harness.notifications)
        let muted = await agentWaitUntil { harness.session.isMicMuted }
        XCTAssertTrue(muted)
        XCTAssertEqual(harness.coordinator.banner, "Paused for a call. Tap to resume.")
        XCTAssertEqual(harness.transport.micMutedStates, [true])

        postInterruption(.ended, on: harness.notifications)
        // Give a late handler time to act: the end of an interruption must not unmute on its own.
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(harness.session.isMicMuted)
        XCTAssertEqual(harness.coordinator.banner, "Paused for a call. Tap to resume.")

        await harness.coordinator.resume()
        XCTAssertFalse(harness.session.isMicMuted)
        XCTAssertNil(harness.coordinator.banner)
        XCTAssertEqual(harness.transport.micMutedStates, [true, false])
    }

    func testResumeReactivatesTheAudioSessionBeforeUnmuting() async {
        let log = CallLog()
        let (session, transport) = makeSession(script: .liveOnStart)
        let notifications = NotificationCenter()
        let coordinator = AgentAudioCoordinator(
            session: session, dictation: FakeDictation(log: log),
            permission: FakePermission(granted: true, log: log), notificationCenter: notifications,
            activateAudioSession: { log.append("activateAudioSession, mic \(transport.micMutedStates)") }
        )
        await coordinator.startVoice()
        postInterruption(.began, on: notifications)
        _ = await agentWaitUntil { session.isMicMuted }

        await coordinator.resume()

        XCTAssertEqual(log.entries.last, "activateAudioSession, mic [true]")
        XCTAssertEqual(transport.micMutedStates, [true, false])
    }

    /// The voice screen's mute button, after a call: it unmutes by resuming, as the banner does.
    func testUnmutingWithTheVoiceMuteButtonAfterAnInterruptionResumes() async {
        let harness = makeHarness()
        await harness.coordinator.startVoice()
        postInterruption(.began, on: harness.notifications)
        _ = await agentWaitUntil { harness.session.isMicMuted }

        await harness.coordinator.toggleMic()

        XCTAssertEqual(harness.log.entries.last, "activateAudioSession")
        XCTAssertFalse(harness.session.isMicMuted)
        XCTAssertNil(harness.coordinator.banner)
        XCTAssertEqual(harness.transport.micMutedStates, [true, false])

        // Nothing is left of the interruption: the next mute and unmute are plain ones.
        await harness.coordinator.toggleMic()
        await harness.coordinator.toggleMic()
        XCTAssertEqual(harness.log.entries.filter { $0 == "activateAudioSession" }.count, 1)
        XCTAssertEqual(harness.transport.micMutedStates, [true, false, true, false])
    }

    /// The dock's mic, after a call: the same resume.
    func testUnmutingWithTheDockMicAfterAnInterruptionResumes() async {
        let harness = makeHarness()
        await harness.coordinator.startVoice()
        postInterruption(.began, on: harness.notifications)
        _ = await agentWaitUntil { harness.session.isMicMuted }

        await AgentDockView.toggleMic(session: harness.session, audio: harness.coordinator)

        XCTAssertEqual(harness.log.entries.last, "activateAudioSession")
        XCTAssertFalse(harness.session.isMicMuted)
        XCTAssertNil(harness.coordinator.banner)
        XCTAssertEqual(harness.transport.micMutedStates, [true, false])
    }

    /// A call that comes while the user has the microphone muted still takes the audio session, so unmuting
    /// after it reactivates the session too.
    func testUnmutingAfterACallThatFoundTheMicMutedReactivates() async {
        let harness = makeHarness()
        await harness.coordinator.startVoice()
        await harness.coordinator.setMicMuted(true)
        postInterruption(.began, on: harness.notifications)
        _ = await agentWaitUntil { harness.coordinator.banner != nil }

        await harness.coordinator.setMicMuted(false)

        XCTAssertEqual(harness.log.entries.last, "activateAudioSession")
        XCTAssertFalse(harness.session.isMicMuted)
        XCTAssertNil(harness.coordinator.banner)
    }

    func testMutingAndUnmutingWithoutAnInterruptionLeavesTheAudioSessionAlone() async {
        let harness = makeHarness()
        await harness.coordinator.startVoice()

        await AgentDockView.toggleMic(session: harness.session, audio: harness.coordinator)
        await AgentDockView.toggleMic(session: harness.session, audio: harness.coordinator)

        XCTAssertFalse(harness.log.entries.contains("activateAudioSession"), "\(harness.log.entries)")
        XCTAssertEqual(harness.transport.micMutedStates, [true, false])
    }

    func testResumeWaitsForTheInterruptionsMute() async {
        let harness = makeHarness()
        await harness.coordinator.startVoice()
        let gate = AgentTestGate()
        harness.transport.beforeSetMicMuted = { muted in if muted { await gate.wait() } }

        postInterruption(.began, on: harness.notifications)
        let reached = await gate.reached()
        XCTAssertTrue(reached)
        let resume = Task { await harness.coordinator.resume() }
        try? await Task.sleep(for: .milliseconds(30))
        gate.open()
        await resume.value

        XCTAssertEqual(harness.transport.micMutedStates, [true, false])
        XCTAssertFalse(harness.session.isMicMuted)
        XCTAssertNil(harness.coordinator.banner)
    }

    func testStartingVoiceAgainKeepsTheInterruptionBanner() async {
        let harness = makeHarness()
        await harness.coordinator.startVoice()
        postInterruption(.began, on: harness.notifications)
        _ = await agentWaitUntil { harness.session.isMicMuted }

        await harness.coordinator.startVoice()

        XCTAssertEqual(harness.coordinator.banner, "Paused for a call. Tap to resume.")
        XCTAssertTrue(harness.session.isMicMuted)
    }

    func testStartingVoiceClearsTheMicrophoneDeniedBanner() async {
        let log = CallLog()
        let (session, _) = makeSession(script: .liveOnStart)
        final class Answers: AgentMicrophonePermission {
            var granted = [false, true]
            func request() async -> Bool { granted.removeFirst() }
        }
        let coordinator = AgentAudioCoordinator(
            session: session, dictation: FakeDictation(log: log),
            permission: Answers(), notificationCenter: NotificationCenter()
        )
        await coordinator.startVoice()
        XCTAssertEqual(coordinator.banner, "VoiceMux can't use the microphone. Allow it in Settings.")

        await coordinator.startVoice()

        XCTAssertNil(coordinator.banner)
        XCTAssertEqual(session.mode, .voice)
    }

    func testInterruptionOutsideAVoiceConversationIsIgnored() async {
        let harness = makeHarness()
        await harness.session.launch(mode: .text)

        postInterruption(.began, on: harness.notifications)
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertNil(harness.coordinator.banner)
        XCTAssertEqual(harness.transport.micMutedStates, [])
    }

    private func postRouteChange(_ reason: AVAudioSession.RouteChangeReason, on center: NotificationCenter) {
        center.post(
            name: AVAudioSession.routeChangeNotification,
            object: nil,
            userInfo: [AVAudioSessionRouteChangeReasonKey: reason.rawValue]
        )
    }

    /// AirPods taken out or a Bluetooth drop: as a media app pauses, the microphone is muted and the agent stops
    /// talking, so it doesn't go on out of the speaker, until the user resumes. The conversation stays live.
    func testLosingTheOutputDeviceMutesAndPausesTheAgentUntilResumed() async {
        let harness = makeHarness()
        await harness.coordinator.startVoice()

        postRouteChange(.oldDeviceUnavailable, on: harness.notifications)
        let paused = await agentWaitUntil { harness.session.isMicMuted && harness.session.isAgentSpeechPaused }
        XCTAssertTrue(paused)
        let wentLive = await agentWaitUntil { harness.session.phase == .live }
        XCTAssertTrue(wentLive, "\(harness.session.phase)")
        XCTAssertEqual(harness.coordinator.banner, "Headphones disconnected. Tap to resume.")
        XCTAssertEqual(harness.transport.micMutedStates, [true])
        XCTAssertEqual(harness.transport.agentSpeechPausedStates, [true])

        await harness.coordinator.resume()
        XCTAssertFalse(harness.session.isMicMuted)
        XCTAssertFalse(harness.session.isAgentSpeechPaused)
        XCTAssertNil(harness.coordinator.banner)
        XCTAssertEqual(harness.transport.micMutedStates, [true, false])
        XCTAssertEqual(harness.transport.agentSpeechPausedStates, [true, false])
    }

    /// AirPods coming in, or any change that keeps the output, goes on as it is.
    func testANewOutputDeviceChangesNothing() async {
        let harness = makeHarness()
        await harness.coordinator.startVoice()

        postRouteChange(.newDeviceAvailable, on: harness.notifications)
        postRouteChange(.categoryChange, on: harness.notifications)
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertFalse(harness.session.isMicMuted)
        XCTAssertNil(harness.coordinator.banner)
        XCTAssertEqual(harness.transport.agentSpeechPausedStates, [])
    }

    func testLosingTheOutputDeviceOutsideAVoiceConversationIsIgnored() async {
        let harness = makeHarness()
        await harness.session.launch(mode: .text)

        postRouteChange(.oldDeviceUnavailable, on: harness.notifications)
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertNil(harness.coordinator.banner)
        XCTAssertEqual(harness.transport.micMutedStates, [])
        XCTAssertEqual(harness.transport.agentSpeechPausedStates, [])
    }

    func testPermissionDeniedFallsBackToText() async {
        let harness = makeHarness(granted: false)

        await harness.coordinator.startVoice()

        XCTAssertEqual(harness.transport.log.first, "start(text)")
        XCTAssertEqual(harness.session.mode, .text)
        XCTAssertEqual(harness.coordinator.banner, "VoiceMux can't use the microphone. Allow it in Settings.")
        XCTAssertFalse(harness.dictation.isDictationBlocked)
    }

#if DEBUG
    func testComposerRefusesDictationWhileBlocked() async {
        let composer = GhosttyComposerModel(
            dictationController: GhosttyComposerDictationController(
                backend: GhosttyDebugComposerDictationBackend(
                    configuration: GhosttyDebugComposerDictationConfiguration(transcript: "hello")
                ),
                authorizationClient: .debugAuthorized
            )
        )
        composer.isDictationBlocked = true

        composer.startDictation()

        XCTAssertFalse(composer.isDictating)
        XCTAssertEqual(composer.dictationController.phase, .idle)

        composer.isDictationBlocked = false
        composer.startDictation()
        XCTAssertTrue(composer.isDictating)
        composer.cancelDictation()
    }
#endif
}

/// Hears `hypothesis`, then never completes a finish, as a recognizer that hangs on its final result. A cancel
/// lets go at once.
private final class HungFinishDictationBackend: GhosttyComposerDictationBackendProtocol, @unchecked Sendable {
    let requiresSpeechRecognitionAuthorization = false
    private let hypothesis: String

    init(hypothesis: String) {
        self.hypothesis = hypothesis
    }

    func prepare(locale: Locale) {}

    func start(
        id: UInt64,
        locale: Locale,
        requestedAt: UInt64,
        handler: @escaping @Sendable (GhosttyComposerDictationBackendEvent) -> Void
    ) {
        handler(.started)
        handler(.hypothesis(hypothesis))
    }

    func finish(id: UInt64) {}

    func cancel(id: UInt64, completion: @escaping @Sendable () -> Void) {
        completion()
    }

    func cancelAll(completion: @escaping @Sendable () -> Void) {
        completion()
    }
}
