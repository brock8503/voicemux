@testable import VoiceMux
import XCTest

/// A Share or Mark Up tap that fails in the report says so in an error toast whose Try Again runs it again.
@MainActor
final class FeedbackFailureToastTests: XCTestCase {
    override func tearDown() async throws {
        VoiceMuxToastQueue.shared.dismiss()
        try await super.tearDown()
    }

    func testAFailedShareShowsAnErrorToastWhoseTryAgainRunsIt() throws {
        var tries = 0
        FeedbackScreenshotMissing.postFailure(FeedbackScreenshotMissing.shareFailed) { tries += 1 }

        let toast = try XCTUnwrap(VoiceMuxToastQueue.shared.current)
        XCTAssertEqual(toast.message, "Couldn’t add the screenshot and logs")
        XCTAssertEqual(toast.severity, .error)
        XCTAssertEqual(toast.action?.title, "Try Again")
        toast.action?.run()
        XCTAssertEqual(tries, 1)
    }

    func testAFailedMarkUpSaysSo() {
        FeedbackScreenshotMissing.postFailure(FeedbackScreenshotMissing.markupFailed) {}
        XCTAssertEqual(VoiceMuxToastQueue.shared.current?.message, "Couldn’t open Mark Up")
    }
}
