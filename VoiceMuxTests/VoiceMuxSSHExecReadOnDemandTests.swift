import NIOCore
import NIOEmbedded
import XCTest

@testable import VoiceMux

/// A read asked for on a channel that reads on demand happens on the event loop's next turn, not inside the caller:
/// SSH delivers the reads it buffered within `read()`, so a read asked for from a delivery would recurse once per
/// buffered message, and a flood overflowed the event loop's stack.
final class VoiceMuxSSHExecReadOnDemandTests: XCTestCase {
    func testARequestedReadHappensOnTheEventLoopsNextTurn() throws {
        let recorder = ReadRecorder()
        let channel = EmbeddedChannel(handler: recorder)
        let connection = VoiceMuxSSHExecConnection(sessionChannel: channel) { _ in }

        connection.requestRead()
        XCTAssertEqual(recorder.reads, 0, "the read ran inside the caller, where a delivery would recurse")
        channel.embeddedEventLoop.run()
        XCTAssertEqual(recorder.reads, 1)
        _ = try channel.finish()
    }
}

private final class ReadRecorder: ChannelOutboundHandler, @unchecked Sendable {
    typealias OutboundIn = Any
    var reads = 0

    func read(context: ChannelHandlerContext) {
        reads += 1
    }
}
