import NIOCore
import XCTest

@testable import VoiceMux

/// Closing a channel that is already closed is part of a normal teardown, so it is logged at debug; any other
/// close failure stays a warning.
final class VoiceMuxCloseFailureLogTests: XCTestCase {
    /// The phone's export logged NIOCore.ChannelError 6 at each teardown: that code is `alreadyClosed`.
    func testAlreadyClosedIsTheChannelErrorAnExportShowsAsCode6() {
        let error = ChannelError.alreadyClosed as NSError
        XCTAssertEqual(error.domain, "NIOCore.ChannelError")
        XCTAssertEqual(error.code, 6)
    }

    func testOnlyAnAlreadyClosedChannelCountsAsClosedAlready() {
        XCTAssertTrue(VoiceMuxLog.isAlreadyClosed(ChannelError.alreadyClosed))
        let wrapped = NSError(domain: "Citadel", code: 1, userInfo: [NSUnderlyingErrorKey: ChannelError.alreadyClosed])
        XCTAssertTrue(VoiceMuxLog.isAlreadyClosed(wrapped))
        XCTAssertFalse(VoiceMuxLog.isAlreadyClosed(ChannelError.ioOnClosedChannel))
        XCTAssertFalse(VoiceMuxLog.isAlreadyClosed(ChannelError.eof))
        XCTAssertFalse(VoiceMuxLog.isAlreadyClosed(NSError(domain: NSPOSIXErrorDomain, code: 57)))
    }

    func testAnAlreadyClosedChannelIsLoggedAtDebugAndOtherFailuresAtWarning() {
        let settings = VoiceMuxLogSettings.shared
        let wasDetailed = settings.isDetailed
        settings.setDetailed(true)
        defer { settings.setDetailed(wasDetailed) }
        let store = VoiceMuxLogger.shared.store
        store.clear()

        VoiceMuxLog.closeFailed(.ssh, "root.closeFailed", error: ChannelError.alreadyClosed)
        VoiceMuxLog.closeFailed(.ssh, "sftp.sessionCloseFailed", ["path": "/tmp/x"], error: ChannelError.eof)

        store.flush()
        let lines = store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
            .split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 2, "\(lines)")
        XCTAssertTrue(lines[0].contains(" debug ssh root.closeFailed error_domain=NIOCore.ChannelError error_code=6 "),
                      lines[0])
        XCTAssertTrue(lines[1].contains(" warning ssh sftp.sessionCloseFailed path=/tmp/x error_domain=NIOCore.ChannelError "),
                      lines[1])
    }
}
