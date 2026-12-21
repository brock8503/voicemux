import UIKit
import XCTest
@testable import VoiceMux

/// The first-frame tests' launch in process: the seeded session with input-ready reporting and `environment` (a
/// first frame held back, skewed, or a shortened fail deadline), opened with a finger on its row.
@MainActor
enum PaneFirstFrameAppLaunch {
    /// Launches, marks the log events tap after the launch (so a prior test's teardown events can't count), touches
    /// the session's row, and returns the mark.
    @discardableResult
    static func openSession(
        _ environment: [String: String], file: StaticString = #filePath, line: UInt = #line
    ) -> Int {
        AppHarness.launch(AppHarness.seededServerEnvironment.merging(
            environment.merging(["VOICEMUX_UI_TEST_INPUT_READY": "1"]) { $1 }
        ) { $1 })
        let mark = RedrawAppProbe.mark()
        XCTAssertTrue(
            TouchDriver.tap("library.session.resume", timeout: 15), "the library never showed its resume row",
            file: file, line: line
        )
        return mark
    }
}
