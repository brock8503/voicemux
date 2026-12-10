import Combine
import AVFoundation
import Speech
import UIKit
import XCTest
@testable import VoiceMux

@MainActor
final class GhosttyComposerDictationControllerTests: XCTestCase {
    func testCaptureBoundaryStartsOnlyAfterFirstForwardedBuffer() throws {
        var boundary = GhosttyComposerAudioCaptureBoundary()
        let buffer = try captureBuffer(frameLength: 4_800)
        let startHostTime = AVAudioTime.hostTime(forSeconds: 10)
        let time = AVAudioTime(
            hostTime: startHostTime,
            sampleTime: 0,
            atRate: 48_000
        )

        XCTAssertEqual(
            boundary.didForward(buffer, at: time, deliveredAt: startHostTime),
            .recording(firstBuffer: true)
        )
        XCTAssertEqual(
            boundary.didForward(
                buffer,
                at: AVAudioTime(
                    hostTime: startHostTime + AVAudioTime.hostTime(forSeconds: 0.1),
                    sampleTime: 4_800,
                    atRate: 48_000
                ),
                deliveredAt: startHostTime + AVAudioTime.hostTime(forSeconds: 0.1)
            ),
            .recording(firstBuffer: false)
        )
    }

    func testCaptureBoundaryWaitsUntilForwardedAudioCoversStopTime() throws {
        var boundary = GhosttyComposerAudioCaptureBoundary()
        let buffer = try captureBuffer(frameLength: 4_800)
        let startHostTime = AVAudioTime.hostTime(forSeconds: 10)
        let bufferDuration = AVAudioTime.hostTime(forSeconds: 0.1)
        let stopHostTime = startHostTime + AVAudioTime.hostTime(forSeconds: 0.15)

        XCTAssertTrue(boundary.requestStop(at: stopHostTime))
        XCTAssertEqual(
            boundary.didForward(
                buffer,
                at: AVAudioTime(
                    hostTime: startHostTime,
                    sampleTime: 0,
                    atRate: 48_000
                ),
                deliveredAt: startHostTime + bufferDuration
            ),
            .draining
        )
        XCTAssertEqual(
            boundary.didForward(
                buffer,
                at: AVAudioTime(
                    hostTime: startHostTime + bufferDuration,
                    sampleTime: 4_800,
                    atRate: 48_000
                ),
                deliveredAt: startHostTime + (bufferDuration * 2)
            ),
            .covered
        )
        XCTAssertGreaterThanOrEqual(
            try XCTUnwrap(boundary.latestCoveredHostTime),
            stopHostTime
        )
    }

    func testCaptureBoundaryExtrapolatesHostTimeFromCompleteAnchor() throws {
        var boundary = GhosttyComposerAudioCaptureBoundary()
        let buffer = try captureBuffer(frameLength: 4_800)
        let startHostTime = AVAudioTime.hostTime(forSeconds: 10)
        let bufferDuration = AVAudioTime.hostTime(forSeconds: 0.1)

        _ = boundary.didForward(
            buffer,
            at: AVAudioTime(
                hostTime: startHostTime,
                sampleTime: 0,
                atRate: 48_000
            ),
            deliveredAt: startHostTime + bufferDuration
        )
        XCTAssertTrue(
            boundary.requestStop(
                at: startHostTime + AVAudioTime.hostTime(forSeconds: 0.15)
            )
        )

        XCTAssertEqual(
            boundary.didForward(
                buffer,
                at: AVAudioTime(sampleTime: 4_800, atRate: 48_000),
                deliveredAt: startHostTime + (bufferDuration * 2)
            ),
            .covered
        )
        XCTAssertTrue(boundary.hasReliableTimeline)
    }

    func testCaptureBoundaryUsesMeasuredCadenceForHardwareWatchdog() throws {
        var boundary = GhosttyComposerAudioCaptureBoundary()
        let buffer = try captureBuffer(frameLength: 4_800)
        let startHostTime = AVAudioTime.hostTime(forSeconds: 10)
        let interval = AVAudioTime.hostTime(forSeconds: 0.12)

        _ = boundary.didForward(
            buffer,
            at: AVAudioTime(
                hostTime: startHostTime,
                sampleTime: 0,
                atRate: 48_000
            ),
            deliveredAt: startHostTime
        )
        _ = boundary.didForward(
            buffer,
            at: AVAudioTime(
                hostTime: startHostTime + interval,
                sampleTime: 5_760,
                atRate: 48_000
            ),
            deliveredAt: startHostTime + interval
        )

        XCTAssertEqual(boundary.drainWatchdogDuration, 0.6, accuracy: 0.001)
    }

    func testCaptureBoundaryCountsDroppedSampleFrames() throws {
        var boundary = GhosttyComposerAudioCaptureBoundary()
        let buffer = try captureBuffer(frameLength: 4_800)
        let startHostTime = AVAudioTime.hostTime(forSeconds: 10)

        _ = boundary.didForward(
            buffer,
            at: AVAudioTime(
                hostTime: startHostTime,
                sampleTime: 0,
                atRate: 48_000
            ),
            deliveredAt: startHostTime
        )
        _ = boundary.didForward(
            buffer,
            at: AVAudioTime(
                hostTime: startHostTime + AVAudioTime.hostTime(forSeconds: 0.125),
                sampleTime: 6_000,
                atRate: 48_000
            ),
            deliveredAt: startHostTime + AVAudioTime.hostTime(forSeconds: 0.125)
        )

        XCTAssertEqual(boundary.droppedSampleFrames, 1_200)
    }

    func testProgressiveTranscriptPreservesFinalizedPassages() {
        var transcript = GhosttyComposerProgressiveTranscript()

        transcript.apply(AttributedString("First draft"), isFinal: false)
        transcript.apply(AttributedString("First passage. "), isFinal: true)
        transcript.apply(AttributedString("Second dra"), isFinal: false)
        XCTAssertEqual(transcript.text, "First passage. Second dra")

        transcript.apply(AttributedString("Second passage."), isFinal: true)
        XCTAssertEqual(transcript.text, "First passage. Second passage.")
    }

    func testHypothesisBecomesDraftWhenSnapshotIsEmpty() {
        XCTAssertEqual(
            GhosttyComposerDictationDraft.merging(
                snapshot: "",
                hypothesis: "Check the build"
            ),
            "Check the build"
        )
    }

    func testHypothesisIsSeparatedFromExistingDraft() {
        XCTAssertEqual(
            GhosttyComposerDictationDraft.merging(
                snapshot: "Open the project",
                hypothesis: "then run the tests"
            ),
            "Open the project then run the tests"
        )
    }

    func testExistingWhitespaceIsNotDuplicated() {
        XCTAssertEqual(
            GhosttyComposerDictationDraft.merging(
                snapshot: "Open the project\n",
                hypothesis: "Then run the tests"
            ),
            "Open the project\nThen run the tests"
        )
    }

    func testEmptyPartialPreservesSnapshot() {
        XCTAssertEqual(
            GhosttyComposerDictationDraft.merging(
                snapshot: "Keep this draft",
                hypothesis: ""
            ),
            "Keep this draft"
        )
    }

    func testNewPartialReplacesPreviousPartialInsteadOfAppending() {
        let snapshot = "Please"

        XCTAssertEqual(
            GhosttyComposerDictationDraft.merging(
                snapshot: snapshot,
                hypothesis: "review"
            ),
            "Please review"
        )
        XCTAssertEqual(
            GhosttyComposerDictationDraft.merging(
                snapshot: snapshot,
                hypothesis: "review this change"
            ),
            "Please review this change"
        )
    }

    func testAuthorizationTimeDoesNotConsumeBackendStartDeadline() async {
        let backend = DictationBackendSpy(startEvent: .started)
        let controller = GhosttyComposerDictationController(
            backend: backend,
            authorizationClient: .delayedAuthorization(.milliseconds(80)),
            startDeadline: .milliseconds(20)
        )
        var failures: [String] = []

        controller.start(
            draft: "",
            onTranscript: { _ in },
            onFailure: { failures.append($0) }
        )

        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(controller.phase, .starting)
        XCTAssertTrue(failures.isEmpty)
        XCTAssertTrue(backend.actions.isEmpty)

        await waitUntil { controller.phase == .recording }
        XCTAssertTrue(failures.isEmpty)
        controller.stopImmediately()
    }

    /// The speech model unloads after a while unused, so coming back to the app warms dictation again, ready for
    /// the next tap; a dictation under way is left alone.
    func testBecomingActiveRePreparesDictationOnlyWhenIdle() async {
        let backend = DictationBackendSpy(startEvent: .started)
        let notifications = NotificationCenter()
        let controller = GhosttyComposerDictationController(
            backend: backend,
            authorizationClient: .debugAuthorized,
            notificationCenter: notifications
        )
        XCTAssertEqual(backend.prepareCount, 0)

        notifications.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        XCTAssertEqual(backend.prepareCount, 1)

        controller.start(draft: "", onTranscript: { _ in }, onFailure: { _ in })
        await waitUntil { controller.phase == .recording }
        notifications.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        XCTAssertEqual(backend.prepareCount, 1)
        controller.stopImmediately()
    }

    /// A start that never gets going is in the log, request, phases and the deadline, so an exported log shows
    /// where it stopped.
    func testAStartThatTimesOutIsLogged() async {
        let backend = DictationBackendSpy()
        let controller = GhosttyComposerDictationController(
            backend: backend,
            authorizationClient: .authorizedForTests,
            startDeadline: .milliseconds(20)
        )
        controller.start(draft: "", onTranscript: { _ in }, onFailure: { _ in })
        backend.emit(.starting, for: 1)
        await waitUntil { controller.phase == .idle }

        VoiceMuxLog.flush()
        let lines = VoiceMuxLogger.shared.store.files()
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            .joined()
            .split(separator: "\n")
            .suffix(50)
            .joined(separator: "\n")
        XCTAssertTrue(lines.contains("info dictation start.requested id=1"), lines)
        XCTAssertTrue(lines.contains("info dictation phase phase=starting id=1 elapsed_ms="), lines)
        XCTAssertTrue(lines.contains("error dictation start.timedOut id=1 limit_s=0"), lines)
        XCTAssertTrue(lines.contains("warning dictation failed id=1 phase=starting"), lines)
    }

    func testModernBackendAuthorizationOnlyRequestsMicrophoneAccess() async {
        let client = GhosttyComposerDictationAuthorizationClient(
            knownResult: { _ in nil },
            requestSpeechAuthorization: {
                XCTFail("SpeechAnalyzer must not request SFSpeechRecognizer authorization")
                return .denied
            },
            requestMicrophoneAuthorization: { true }
        )

        let result = await client.resolve(requiresSpeechRecognition: false)

        guard case .authorized = result else {
            return XCTFail("Expected microphone-only authorization to succeed")
        }
    }

    func testKnownAuthorizationStartsBackendWithoutTaskHop() {
        let backend = DictationBackendSpy()
        let controller = GhosttyComposerDictationController(
            backend: backend,
            authorizationClient: .authorizedForTests
        )

        controller.start(draft: "", onTranscript: { _ in }, onFailure: { _ in })

        XCTAssertEqual(backend.actions, [.start(1)])
        controller.stopImmediately()
    }

#if DEBUG
    func testDebugBackendExercisesControllerLifecycle() async {
        let transcript = "Review the current changes"
        let controller = GhosttyComposerDictationController(
            backend: GhosttyDebugComposerDictationBackend(
                configuration: GhosttyDebugComposerDictationConfiguration(
                    transcript: transcript
                )
            ),
            authorizationClient: .debugAuthorized
        )
        var transcripts: [String] = []
        var completionCount = 0

        controller.start(
            draft: "Please",
            onTranscript: { transcripts.append($0) },
            onFailure: { _ in XCTFail("Unexpected debug dictation failure") }
        )
        await waitUntil { controller.phase == .recording }
        await waitUntil { transcripts == ["Please \(transcript)"] }

        controller.finish { completionCount += 1 }
        await waitUntil { controller.phase == .idle }

        XCTAssertEqual(completionCount, 1)
        XCTAssertEqual(transcripts, ["Please \(transcript)"])
    }

    func testDebugBackendStopBeforeHypothesisStillDeliversTranscript() async {
        let transcript = "Review the current changes"
        let controller = GhosttyComposerDictationController(
            backend: GhosttyDebugComposerDictationBackend(
                configuration: GhosttyDebugComposerDictationConfiguration(
                    transcript: transcript
                )
            ),
            authorizationClient: .debugAuthorized
        )
        var transcripts: [String] = []
        var completionCount = 0

        controller.start(
            draft: "",
            onTranscript: { transcripts.append($0) },
            onFailure: { _ in XCTFail("Unexpected debug dictation failure") }
        )
        await waitUntil { controller.phase == .recording }
        XCTAssertEqual(transcripts, [])

        controller.finish { completionCount += 1 }
        await waitUntil { controller.phase == .idle }

        XCTAssertEqual(completionCount, 1)
        XCTAssertEqual(transcripts, [transcript])
    }

    func testDebugBackendNoSpeechUsesControllerFailurePath() async {
        let controller = GhosttyComposerDictationController(
            backend: GhosttyDebugComposerDictationBackend(
                configuration: GhosttyDebugComposerDictationConfiguration(
                    transcript: nil
                )
            ),
            authorizationClient: .debugAuthorized
        )
        var failures: [String] = []

        controller.start(
            draft: "Keep this",
            onTranscript: { _ in },
            onFailure: { failures.append($0) }
        )
        await waitUntil { controller.phase == .recording }
        controller.finish()
        await waitUntil { controller.phase == .idle }

        XCTAssertEqual(failures, ["No speech detected. Try again."])
    }

    func testDebugBackendCancelSuppressesDelayedTranscriptAndCanRestart() async {
        let controller = GhosttyComposerDictationController(
            backend: GhosttyDebugComposerDictationBackend(
                configuration: GhosttyDebugComposerDictationConfiguration(
                    transcript: "Delayed transcript"
                )
            ),
            authorizationClient: .debugAuthorized
        )
        var transcripts: [String] = []

        controller.start(
            draft: "Keep this",
            onTranscript: { transcripts.append($0) },
            onFailure: { _ in XCTFail("Unexpected debug dictation failure") }
        )
        await waitUntil { controller.phase == .recording }
        controller.cancel()
        try? await Task.sleep(for: .milliseconds(450))

        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(transcripts, ["Keep this"])

        controller.start(
            draft: "",
            onTranscript: { _ in },
            onFailure: { _ in XCTFail("Debug dictation did not restart") }
        )
        await waitUntil { controller.phase == .recording }
        controller.stopImmediately()
    }

    func testDebugConfigurationPreservesNoSpeechPrecedence() {
        XCTAssertNil(
            GhosttyDebugComposerDictationConfiguration.current(environment: [:])
        )
        XCTAssertEqual(
            GhosttyDebugComposerDictationConfiguration.current(
                environment: ["VOICEMUX_DEBUG_DICTATION_TRANSCRIPT": "Transcript"]
            )?.transcript,
            "Transcript"
        )
        let noSpeech = GhosttyDebugComposerDictationConfiguration.current(
            environment: [
                "VOICEMUX_DEBUG_DICTATION_NO_SPEECH": "1",
                "VOICEMUX_DEBUG_DICTATION_TRANSCRIPT": "Ignored",
            ]
        )
        XCTAssertNotNil(noSpeech)
        XCTAssertNil(noSpeech?.transcript)
    }
#endif

    func testBackendStartDeadlineCancelsRunAndReportsFailure() async {
        let backend = DictationBackendSpy()
        let controller = GhosttyComposerDictationController(
            backend: backend,
            authorizationClient: .authorizedForTests,
            startDeadline: .milliseconds(20)
        )
        var failures: [String] = []

        controller.start(
            draft: "",
            onTranscript: { _ in },
            onFailure: { failures.append($0) }
        )
        backend.emit(.starting, for: 1)

        await waitUntil { controller.phase == .idle }
        XCTAssertEqual(failures, ["Couldn’t start dictation. Try again."])
        XCTAssertEqual(backend.actions, [.start(1), .cancel(1)])
    }

    func testBackendPreparationDoesNotConsumeAudioStartDeadline() async {
        let backend = DictationBackendSpy()
        let controller = GhosttyComposerDictationController(
            backend: backend,
            authorizationClient: .authorizedForTests,
            startDeadline: .milliseconds(20)
        )
        var failures: [String] = []

        controller.start(
            draft: "",
            onTranscript: { _ in },
            onFailure: { failures.append($0) }
        )
        backend.emit(.preparing, for: 1)

        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(controller.phase, .preparing)
        XCTAssertTrue(failures.isEmpty)

        backend.emit(.starting, for: 1)
        backend.emit(.started, for: 1)
        await waitUntil { controller.phase == .recording }
        XCTAssertTrue(failures.isEmpty)
        controller.stopImmediately()
    }

    func testCancelRestoresSnapshotAndIgnoresStaleBackendEvents() async {
        let backend = DictationBackendSpy()
        let controller = GhosttyComposerDictationController(
            backend: backend,
            authorizationClient: .authorizedForTests
        )
        var transcripts: [String] = []
        var failures: [String] = []

        controller.start(
            draft: "Keep this",
            onTranscript: { transcripts.append($0) },
            onFailure: { failures.append($0) }
        )
        await waitUntil { backend.actions.contains(.start(1)) }
        backend.emit(.started, for: 1)
        await waitUntil { controller.phase == .recording }

        controller.cancel()
        backend.emit(.hypothesis("stale text"), for: 1)
        backend.emit(.completed, for: 1)
        backend.emit(.failed("stale failure"), for: 1)
        try? await Task.sleep(for: .milliseconds(20))

        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(transcripts, ["Keep this"])
        XCTAssertTrue(failures.isEmpty)
        XCTAssertEqual(backend.actions, [.start(1), .cancel(1)])
    }

    func testFinishSubmitsOneFinalTranscriptAndCompletesOnce() async {
        let backend = DictationBackendSpy()
        let controller = GhosttyComposerDictationController(
            backend: backend,
            authorizationClient: .authorizedForTests
        )
        var transcripts: [String] = []
        var completionCount = 0

        controller.start(
            draft: "Please",
            onTranscript: { transcripts.append($0) },
            onFailure: { _ in XCTFail("Unexpected dictation failure") }
        )
        await waitUntil { backend.actions.contains(.start(1)) }
        backend.emit(.started, for: 1)
        await waitUntil { controller.phase == .recording }

        controller.finish { completionCount += 1 }
        XCTAssertEqual(controller.phase, .transcribing)
        XCTAssertEqual(backend.actions, [.start(1), .finish(1)])

        backend.emit(.hypothesis("review this"), for: 1)
        backend.emit(.completed, for: 1)
        await waitUntil { controller.phase == .idle }
        backend.emit(.hypothesis("duplicate"), for: 1)
        backend.emit(.completed, for: 1)
        try? await Task.sleep(for: .milliseconds(20))

        XCTAssertEqual(transcripts, ["Please review this"])
        XCTAssertEqual(completionCount, 1)
        XCTAssertEqual(backend.actions, [.start(1), .finish(1), .cancel(1)])
    }

    func testFinishWhileTranscribingQueuesCompletionForTheFinalTranscript() async {
        let backend = DictationBackendSpy()
        let controller = GhosttyComposerDictationController(
            backend: backend,
            authorizationClient: .authorizedForTests
        )
        var completionCount = 0

        controller.start(draft: "", onTranscript: { _ in }, onFailure: { _ in })
        backend.emit(.started, for: 1)
        await waitUntil { controller.phase == .recording }

        controller.finish()
        controller.finish { completionCount += 1 }
        // A later plain finish, as the app going to the background makes, keeps the queued completion.
        controller.finish()
        XCTAssertTrue(controller.hasQueuedCompletion)
        backend.emit(.hypothesis("final words"), for: 1)
        backend.emit(.completed, for: 1)
        await waitUntil { controller.phase == .idle }

        XCTAssertEqual(completionCount, 1)
        XCTAssertFalse(controller.hasQueuedCompletion)
        XCTAssertEqual(backend.actions, [.start(1), .finish(1), .cancel(1)])
    }

    func testFinishWhileStartingStopsOnceRecordingBeginsAndCompletesAfterTheFinalTranscript() async {
        let backend = DictationBackendSpy()
        let controller = GhosttyComposerDictationController(
            backend: backend,
            authorizationClient: .authorizedForTests
        )
        var completionCount = 0

        controller.start(draft: "", onTranscript: { _ in }, onFailure: { _ in })
        await waitUntil { backend.actions.contains(.start(1)) }
        XCTAssertEqual(controller.phase, .starting)

        controller.finish { completionCount += 1 }
        XCTAssertTrue(controller.hasQueuedCompletion)
        XCTAssertEqual(backend.actions, [.start(1)])

        backend.emit(.started, for: 1)
        await waitUntil { controller.phase == .transcribing }
        XCTAssertEqual(backend.actions, [.start(1), .finish(1)])

        backend.emit(.hypothesis("hello"), for: 1)
        backend.emit(.completed, for: 1)
        await waitUntil { controller.phase == .idle }
        XCTAssertEqual(completionCount, 1)
    }

    /// Send tapped after Stop, while the recognizer is still finalizing, sends the final transcript once it lands.
    func testComposerSendAfterStopSendsTheFinalTranscript() async {
        let backend = DictationBackendSpy()
        let composer = GhosttyComposerModel(
            dictationController: GhosttyComposerDictationController(
                backend: backend,
                authorizationClient: .authorizedForTests
            )
        )
        var pastedMessages: [String] = []
        let destination = GhosttyComposerSubmissionDestination(
            workspaceID: UUID(),
            surfaceID: UUID(),
            destinationLabel: nil,
            makeAttachmentTransferService: { FailingComposerAttachmentTransferService() },
            prepareTerminalInput: {},
            sendPaste: { message in
                pastedMessages.append(message)
                return true
            },
            sendEnter: { true }
        )

        composer.startDictation()
        backend.emit(.started, for: 1)
        await waitUntil { composer.dictationController.phase == .recording }
        backend.emit(.hypothesis("run the"), for: 1)
        await waitUntil { composer.draft == "run the" }

        let tapStop: () -> Void = composer.finishDictation
        tapStop()
        XCTAssertEqual(composer.dictationController.phase, .transcribing)
        composer.submit(to: destination)

        backend.emit(.hypothesis("run the tests"), for: 1)
        backend.emit(.completed, for: 1)
        await waitUntil { !pastedMessages.isEmpty && !composer.isSubmitting }

        XCTAssertEqual(pastedMessages, ["run the tests"])
        XCTAssertEqual(composer.draft, "")
        XCTAssertNil(composer.statusMessage)
    }

    func testFinalizationFailureDoesNotSubmitPartialTranscript() async {
        let backend = DictationBackendSpy()
        let controller = GhosttyComposerDictationController(
            backend: backend,
            authorizationClient: .authorizedForTests
        )
        var failures: [String] = []
        var completionCount = 0

        controller.start(
            draft: "Keep",
            onTranscript: { _ in },
            onFailure: { failures.append($0) }
        )
        backend.emit(.started, for: 1)
        await waitUntil { controller.phase == .recording }
        backend.emit(.hypothesis("this partial"), for: 1)

        controller.finish { completionCount += 1 }
        backend.emit(.recognitionFailed, for: 1)
        await waitUntil { controller.phase == .idle }

        XCTAssertEqual(completionCount, 0)
        XCTAssertEqual(failures, ["Dictation stopped unexpectedly. Try again."])
        XCTAssertEqual(backend.actions, [.start(1), .finish(1), .cancel(1)])
    }

    /// A call, the microphone going away or an audio reset stops dictation saying why, logs it, and the next tap
    /// starts a fresh run.
    func testALostMicrophoneStopsDictationWithItsReasonAndTheNextTapStartsAgain() async {
        let backend = DictationBackendSpy()
        let controller = GhosttyComposerDictationController(
            backend: backend,
            authorizationClient: .authorizedForTests
        )
        let store = VoiceMuxLogger.shared.store
        store.clear()
        var failures: [String] = []

        controller.start(draft: "", onTranscript: { _ in }, onFailure: { failures.append($0) })
        backend.emit(.started, for: 1)
        await waitUntil { controller.phase == .recording }
        backend.emit(.captureLost(.interruption), for: 1)
        await waitUntil { controller.phase == .idle }
        XCTAssertEqual(failures, [GhosttyComposerCaptureLoss.interruption.userMessage])

        controller.start(draft: "", onTranscript: { _ in }, onFailure: { failures.append($0) })
        await waitUntil { backend.actions.count >= 3 }
        XCTAssertEqual(backend.actions.prefix(2), [.start(1), .cancel(1)])
        guard case .start(let secondRun)? = backend.actions.last else {
            return XCTFail("no second start: \(backend.actions)")
        }
        backend.emit(.started, for: secondRun)
        await waitUntil { controller.phase == .recording }

        store.flush()
        let text = store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
        XCTAssertTrue(text.contains(" warning dictation failed id=1 phase=recording reason=interruption "), text)
    }

    func testCancelDuringAuthorizationNeverStartsBackend() async {
        let backend = DictationBackendSpy()
        let controller = GhosttyComposerDictationController(
            backend: backend,
            authorizationClient: .delayedAuthorization(.milliseconds(80))
        )

        controller.start(draft: "", onTranscript: { _ in }, onFailure: { _ in })
        controller.stopImmediately()

        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(backend.actions.isEmpty)
    }

    func testAudioLevelOnlyInvalidatesMeterModel() async {
        let backend = DictationBackendSpy()
        let controller = GhosttyComposerDictationController(
            backend: backend,
            authorizationClient: .authorizedForTests
        )

        controller.start(draft: "", onTranscript: { _ in }, onFailure: { _ in })
        await waitUntil { backend.actions.contains(.start(1)) }
        backend.emit(.started, for: 1)
        await waitUntil { controller.phase == .recording }

        var controllerUpdateCount = 0
        var meterUpdateCount = 0
        let controllerObservation = controller.objectWillChange.sink {
            controllerUpdateCount += 1
        }
        let meterObservation = controller.audioLevelModel.objectWillChange.sink {
            meterUpdateCount += 1
        }

        backend.emit(.audioLevel(0.75), for: 1)
        await waitUntil { controller.audioLevelModel.levels.last == 0.75 }

        XCTAssertEqual(controllerUpdateCount, 0)
        XCTAssertEqual(meterUpdateCount, 1)
        withExtendedLifetime((controllerObservation, meterObservation)) {}
        controller.stopImmediately()
    }

    func testDictationPhaseComposerPresentation() {
        typealias Phase = GhosttyComposerDictationPhase
        let expected: [(Phase, Phase.ComposerStatus, Phase.ComposerControl)] = [
            (.idle, .none, .dictate),
            (.preparing, .message("Preparing dictation…"), .progress),
            (.starting, .message("Starting…"), .progress),
            (.recording, .meter, .stop),
            (.transcribing, .message("Transcribing…"), .progress),
        ]

        for (phase, status, control) in expected {
            XCTAssertEqual(phase.composerStatus, status, "\(phase)")
            XCTAssertEqual(phase.composerControl, control, "\(phase)")
        }
    }

    func testSpeechAnalyzerAudioProcessorConvertsAndFlushesMicrophoneAudio() async throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("SpeechAnalyzer needs iOS 26.") }
        let microphone = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 1,
            interleaved: false
        ))
        let analyzer = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16_000,
            channels: 1,
            interleaved: true
        ))
        let (inputs, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        let processor = try GhosttySpeechAnalyzerAudioProcessor(
            inputFormat: microphone,
            analyzerFormat: analyzer,
            continuation: continuation,
            onLevel: { _ in }
        )

        // Ten 100 ms buffers, then one second in a single buffer, which needs
        // more room than the processor's initial output capacity.
        var sentFrames = 0
        for frameCount in Array(repeating: 4_800, count: 10) + [48_000] {
            let buffer = try sineBuffer(format: microphone, frameCount: frameCount, startFrame: sentFrames)
            XCTAssertTrue(processor.accept(buffer, at: AVAudioTime(hostTime: 0)))
            sentFrames += frameCount
        }
        XCTAssertTrue(processor.finish())
        let lateBuffer = try sineBuffer(format: microphone, frameCount: 4_800, startFrame: sentFrames)
        XCTAssertFalse(processor.accept(lateBuffer, at: AVAudioTime(hostTime: 0)))

        var receivedFrames = 0
        var peak = 0
        for await input in inputs {
            // AnalyzerInput.buffer builds a new buffer on each access, so
            // keep one alive while reading its samples.
            let buffer = input.buffer
            XCTAssertEqual(buffer.format, analyzer)
            try withExtendedLifetime(buffer) {
                let samples = try XCTUnwrap(buffer.int16ChannelData?[0])
                for index in 0..<Int(buffer.frameLength) {
                    peak = max(peak, abs(Int(samples[index])))
                }
            }
            receivedFrames += Int(buffer.frameLength)
        }
        XCTAssertEqual(receivedFrames, sentFrames / 3)
        XCTAssertGreaterThan(peak, Int(Int16.max) / 4)
    }

    func testSpeechAnalyzerAudioProcessorCancelEndsInputWithoutFlushing() async throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("SpeechAnalyzer needs iOS 26.") }
        let microphone = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 1,
            interleaved: false
        ))
        let analyzer = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16_000,
            channels: 1,
            interleaved: true
        ))
        let (inputs, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        let processor = try GhosttySpeechAnalyzerAudioProcessor(
            inputFormat: microphone,
            analyzerFormat: analyzer,
            continuation: continuation,
            onLevel: { _ in }
        )
        let buffer = try sineBuffer(format: microphone, frameCount: 4_800, startFrame: 0)
        XCTAssertTrue(processor.accept(buffer, at: AVAudioTime(hostTime: 0)))

        processor.cancel()

        XCTAssertFalse(processor.accept(buffer, at: AVAudioTime(hostTime: 0)))
        var receivedFrames = 0
        for await input in inputs {
            receivedFrames += Int(input.buffer.frameLength)
        }
        XCTAssertLessThanOrEqual(receivedFrames, 4_800 / 3)
    }

    private func sineBuffer(
        format: AVAudioFormat,
        frameCount: Int,
        startFrame: Int
    ) throws -> AVAudioPCMBuffer {
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(frameCount)
        ))
        buffer.frameLength = AVAudioFrameCount(frameCount)
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        for index in 0..<frameCount {
            let time = Float(startFrame + index) / Float(format.sampleRate)
            samples[index] = 0.5 * sinf(2 * .pi * 440 * time)
        }
        return buffer
    }

    private func waitUntil(
        timeout: Duration = .seconds(1),
        _ condition: @MainActor () -> Bool
    ) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out waiting for dictation state")
    }

    private func captureBuffer(frameLength: AVAudioFrameCount) throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(
            AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)
        )
        let buffer = try XCTUnwrap(
            AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameLength)
        )
        buffer.frameLength = frameLength
        return buffer
    }
}

/// Records what the controller asks of its backend and emits the backend's events on demand.
final class DictationBackendSpy: GhosttyComposerDictationBackendProtocol,
    @unchecked Sendable
{
    let requiresSpeechRecognitionAuthorization = true

    enum Action: Equatable {
        case start(UInt64)
        case finish(UInt64)
        case cancel(UInt64)
        case cancelAll
    }

    private let lock = NSLock()
    private let startEvent: GhosttyComposerDictationBackendEvent?
    private let completesCancellationImmediately: Bool
    private var storedActions: [Action] = []
    private var handlers: [UInt64: @Sendable (GhosttyComposerDictationBackendEvent) -> Void] = [:]
    private var pendingCancellations: [@Sendable () -> Void] = []

    init(
        startEvent: GhosttyComposerDictationBackendEvent? = nil,
        completesCancellationImmediately: Bool = true
    ) {
        self.startEvent = startEvent
        self.completesCancellationImmediately = completesCancellationImmediately
    }

    var actions: [Action] {
        lock.lock()
        defer { lock.unlock() }
        return storedActions
    }

    var prepareCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedPrepareCount
    }
    private var storedPrepareCount = 0

    func prepare(locale: Locale) {
        lock.lock()
        storedPrepareCount += 1
        lock.unlock()
    }

    func start(
        id: UInt64,
        locale: Locale,
        requestedAt: UInt64,
        handler: @escaping @Sendable (GhosttyComposerDictationBackendEvent) -> Void
    ) {
        lock.lock()
        storedActions.append(.start(id))
        handlers[id] = handler
        lock.unlock()
        if let startEvent {
            handler(startEvent)
        }
    }

    func finish(id: UInt64) {
        append(.finish(id))
    }

    func cancel(id: UInt64, completion: @escaping @Sendable () -> Void) {
        lock.lock()
        storedActions.append(.cancel(id))
        if completesCancellationImmediately {
            lock.unlock()
            completion()
        } else {
            pendingCancellations.append(completion)
            lock.unlock()
        }
    }

    func cancelAll(completion: @escaping @Sendable () -> Void) {
        append(.cancelAll)
        completion()
    }

    func emit(_ event: GhosttyComposerDictationBackendEvent, for id: UInt64) {
        lock.lock()
        let handler = handlers[id]
        lock.unlock()
        handler?(event)
    }

    func completePendingCancellations() {
        lock.lock()
        let completions = pendingCancellations
        pendingCancellations.removeAll()
        lock.unlock()
        completions.forEach { $0() }
    }

    private func append(_ action: Action) {
        lock.lock()
        storedActions.append(action)
        lock.unlock()
    }
}

extension GhosttyComposerDictationAuthorizationClient {
    static let authorizedForTests = Self(
        knownResult: { _ in .authorized },
        requestSpeechAuthorization: { .authorized },
        requestMicrophoneAuthorization: { true }
    )

    static func delayedAuthorization(_ delay: Duration) -> Self {
        Self(
            knownResult: { _ in nil },
            requestSpeechAuthorization: {
                try? await Task.sleep(for: delay)
                return .authorized
            },
            requestMicrophoneAuthorization: { true }
        )
    }
}
