import XCTest
@testable import VoiceMux

/// A page the drawer couldn't open was a blank page and a log line; it is a toast with Try Again, which loads it
/// again. A load cancelled by the next one says nothing.
@MainActor
final class TerminalPreviewWebLoadToastTests: XCTestCase {
    func testAPageThatCouldNotOpenIsAToastWithTryAgain() {
        let toasts = VoiceMuxToastQueue(announce: { _ in })
        let sink = TestLogSink()
        var retried = 0
        TerminalPreviewWebLoadFailure.report(
            NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost), toasts: toasts, logger: sink.logger
        ) { retried += 1 }

        XCTAssertEqual(toasts.current?.message, "Couldn’t open the page")
        XCTAssertEqual(toasts.current?.severity, .error)
        XCTAssertEqual(toasts.current?.action?.title, "Try Again")
        toasts.current?.action?.run()
        XCTAssertEqual(retried, 1)
    }

    func testACancelledLoadSaysNothing() {
        let toasts = VoiceMuxToastQueue(announce: { _ in })
        TerminalPreviewWebLoadFailure.report(
            NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled), toasts: toasts, logger: TestLogSink().logger
        ) {}
        XCTAssertNil(toasts.current)
    }
}
