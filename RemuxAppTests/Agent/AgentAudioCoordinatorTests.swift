import AVFAudio
import XCTest
@testable import Remux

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

        func cancelDictation() {
            log.append("cancelDictation")
            isDictating = false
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

    private func makeHarness(isDictating: Bool = false, granted: Bool = true) -> Harness {
        let log = CallLog()
        let (session, transport) = makeSession(script: .liveOnStart)
        transport.beforeStart = { log.append("start") }
        let dictation = FakeDictation(isDictating: isDictating, log: log)
        let notifications = NotificationCenter()
        let coordinator = AgentAudioCoordinator(
            session: session,
            dictation: dictation,
            permission: FakePermission(granted: granted, log: log),
            notificationCenter: notifications
        )
        return Harness(
            coordinator: coordinator, session: session, transport: transport,
            dictation: dictation, notifications: notifications, log: log
        )
    }

    private func postInterruption(_ type: AVAudioSession.InterruptionType, on center: NotificationCenter) {
        center.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [AVAudioSessionInterruptionTypeKey: type.rawValue]
        )
    }

    func testVoiceStartCancelsDictationFirst() async {
        let harness = makeHarness(isDictating: true)

        await harness.coordinator.startVoice()

        XCTAssertEqual(harness.log.entries, ["cancelDictation", "permission", "start"])
        XCTAssertEqual(harness.transport.log.first, "start(voice)")
        XCTAssertEqual(harness.session.mode, .voice)
        XCTAssertEqual(harness.session.phase, .live)
    }

    func testVoiceStartWithoutDictationDoesNotCancelIt() async {
        let harness = makeHarness(isDictating: false)

        await harness.coordinator.startVoice()

        XCTAssertEqual(harness.log.entries, ["permission", "start"])
    }

    func testDictationBlockedWhileVoiceLiveAndUnblockedAfter() async {
        let harness = makeHarness()
        XCTAssertFalse(harness.dictation.isDictationBlocked)

        await harness.coordinator.startVoice()
        XCTAssertEqual(harness.session.phase, .live)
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

    func testTextConversationDoesNotBlockDictation() async {
        let harness = makeHarness()

        await harness.session.launch(mode: .text)

        XCTAssertEqual(harness.session.phase, .live)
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

    func testInterruptionOutsideAVoiceConversationIsIgnored() async {
        let harness = makeHarness()
        await harness.session.launch(mode: .text)

        postInterruption(.began, on: harness.notifications)
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertNil(harness.coordinator.banner)
        XCTAssertEqual(harness.transport.micMutedStates, [])
    }

    func testRouteChangeKeepsTheVoiceConversation() async {
        let harness = makeHarness()
        await harness.coordinator.startVoice()

        harness.notifications.post(
            name: AVAudioSession.routeChangeNotification,
            object: nil,
            userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue]
        )
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(harness.session.phase, .live)
        XCTAssertFalse(harness.session.isMicMuted)
        XCTAssertNil(harness.coordinator.banner)
    }

    func testPermissionDeniedFallsBackToText() async {
        let harness = makeHarness(granted: false)

        await harness.coordinator.startVoice()

        XCTAssertEqual(harness.transport.log.first, "start(text)")
        XCTAssertEqual(harness.session.mode, .text)
        XCTAssertEqual(harness.coordinator.banner, "Remux can't use the microphone. Allow it in Settings.")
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
