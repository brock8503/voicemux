import AVFoundation
@testable import VoiceMux
import XCTest

/// The controller's start deadline begins at `.starting`. Starting the analyzer loads the speech model, which on a
/// cold launch outlasted the 8 s deadline ("Starting…", then "Couldn't start dictation", and an instant retry), so
/// it belongs to preparing: `.starting` comes once the analyzer is running, and the deadline covers the microphone.
/// The microphone starts alongside the model rather than after it, and goes again if the analyzer doesn't start.
final class GhosttySpeechAnalyzerStartSequenceTests: XCTestCase {
    private struct AnalyzerFailed: Error {}

    func testTheMicrophoneStartsBeforeTheAnalyzerHasLoadedItsModel() async throws {
        var steps: [String] = []
        try await GhosttySpeechAnalyzerStartSequence.run(
            report: { event in
                switch event {
                case .preparing: steps.append("report preparing")
                case .starting: steps.append("report starting")
                default: steps.append("report other")
                }
            },
            prepare: { steps.append("prepare"); return 1 },
            beginCapture: { _ in steps.append("begin capture"); return "capture" },
            startAnalysis: { _ in
                steps.append("analysis started with \(steps.contains("begin capture") ? "" : "no ")capture")
                return true
            },
            awaitCapture: { _ in steps.append("await capture") },
            cancelCapture: { _ in steps.append("cancel capture") }
        )

        XCTAssertEqual(steps, [
            "report preparing", "prepare", "begin capture", "analysis started with capture", "report starting",
            "await capture",
        ])
    }

    func testAStartNoLongerWantedCancelsTheCaptureWithoutReportingStarting() async throws {
        var steps: [String] = []
        try await GhosttySpeechAnalyzerStartSequence.run(
            report: { if case .starting = $0 { steps.append("report starting") } },
            prepare: { 1 },
            beginCapture: { _ in "capture" },
            startAnalysis: { _ in false },
            awaitCapture: { _ in steps.append("await capture") },
            cancelCapture: { steps.append("cancel \($0)") }
        )

        XCTAssertEqual(steps, ["cancel capture"])
    }

    func testAnAnalyzerThatFailsToStartCancelsTheCaptureAndFails() async {
        var steps: [String] = []
        do {
            try await GhosttySpeechAnalyzerStartSequence.run(
                report: { if case .starting = $0 { steps.append("report starting") } },
                prepare: { 1 },
                beginCapture: { _ in "capture" },
                startAnalysis: { _ in throw AnalyzerFailed() },
                awaitCapture: { _ in steps.append("await capture") },
                cancelCapture: { steps.append("cancel \($0)") }
            )
            XCTFail("the start succeeded")
        } catch {
            XCTAssertTrue(error is AnalyzerFailed)
        }

        XCTAssertEqual(steps, ["cancel capture"])
    }

    func testNothingIsCapturedWhenPreparingEndsTheStart() async throws {
        var steps: [String] = []
        try await GhosttySpeechAnalyzerStartSequence.run(
            report: { _ in },
            prepare: { () -> Int? in nil },
            beginCapture: { _ in steps.append("begin capture"); return "capture" },
            startAnalysis: { _ in steps.append("start analysis"); return true },
            awaitCapture: { _ in },
            cancelCapture: { _ in }
        )

        XCTAssertEqual(steps, [])
    }

    /// The analyzer can fail before the capture's start has reached its queue: the cancel comes first, and the
    /// microphone must not start after it.
    func testACaptureCancelledBeforeItStartsNeverStarts() async {
        let capture = GhosttyComposerAudioCaptureSession()
        capture.cancel()
        do {
            _ = try await capture.begin(
                makeConsumer: { _ in UnusedCaptureConsumer() },
                onStarted: {},
                onFailure: { _ in }
            )
            XCTFail("the capture started after it was cancelled")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    /// Listening shows once the analyzer is running and the microphone has started, whichever is last, and only
    /// once: not at the first buffer, which iOS delivers only after 100 ms of audio has filled it.
    func testListeningIsReportedOnceBothTheAnalyzerAndTheMicrophoneHaveStarted() {
        var microphoneFirst = GhosttySpeechAnalyzerListeningGate()
        XCTAssertFalse(microphoneFirst.microphoneStarted())
        XCTAssertTrue(microphoneFirst.analyzerRunning())
        XCTAssertFalse(microphoneFirst.microphoneStarted())
        XCTAssertFalse(microphoneFirst.analyzerRunning())

        var analyzerFirst = GhosttySpeechAnalyzerListeningGate()
        XCTAssertFalse(analyzerFirst.analyzerRunning())
        XCTAssertTrue(analyzerFirst.microphoneStarted())
        XCTAssertFalse(analyzerFirst.microphoneStarted())
    }
}

private final class UnusedCaptureConsumer: GhosttyComposerAudioCaptureConsumer, @unchecked Sendable {
    func accept(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) -> Bool { false }
    func finish() -> Bool { false }
    func cancel() {}
}
