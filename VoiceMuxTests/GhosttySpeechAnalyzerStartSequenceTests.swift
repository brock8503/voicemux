@testable import VoiceMux
import XCTest

/// The controller's start deadline begins at `.starting`. Starting the analyzer loads the speech model, which on a
/// cold launch outlasted the 8 s deadline ("Starting…", then "Couldn't start dictation", and an instant retry), so
/// it belongs to preparing: `.starting` comes once the analyzer is running, and the deadline covers the microphone.
final class GhosttySpeechAnalyzerStartSequenceTests: XCTestCase {
    func testStartingIsReportedOnlyOnceTheAnalyzerIsRunning() async throws {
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
            startAnalysis: { _ in steps.append("start analysis"); return true },
            startCapture: { _ in steps.append("start capture") }
        )

        XCTAssertEqual(steps, ["report preparing", "prepare", "start analysis", "report starting", "start capture"])
    }

    func testAStartNoLongerWantedStopsWithoutReportingStarting() async throws {
        var steps: [String] = []
        try await GhosttySpeechAnalyzerStartSequence.run(
            report: { if case .starting = $0 { steps.append("report starting") } },
            prepare: { 1 },
            startAnalysis: { _ in false },
            startCapture: { _ in steps.append("start capture") }
        )

        XCTAssertEqual(steps, [])
    }
}
