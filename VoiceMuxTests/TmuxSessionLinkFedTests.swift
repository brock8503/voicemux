import Foundation
import XCTest

@testable import VoiceMux

/// The link tells its transport how much of the output it read has been fed, so an SSH transport can stop reading
/// a flood the session hasn't caught up with (`SSHTmuxInboundFlow`).
@MainActor
final class TmuxSessionLinkFedTests: XCTestCase {
    func testEachChunkTheSessionFeedsIsReportedToTheTransport() async throws {
        let runtime = try GhosttyKitRuntime()
        let transport = FedRecordingTransport()
        let controller = TmuxSessionController(callbacks: TmuxSessionController.Callbacks())
        let link = TmuxSessionLink(controller: controller, transport: transport)

        try await link.start(viewport: .default)
        transport.yield(Data("%output %1 hello\n".utf8))

        let expected = FedRecordingTransport.startup.count + "%output %1 hello\n".utf8.count
        for _ in 0..<400 where transport.fedTotal != expected {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(transport.fedTotal, expected, "the transport never heard the output was fed")

        await link.stop()
        await withCheckedContinuation { continuation in
            controller.shutdown { continuation.resume() }
        }
        withExtendedLifetime(runtime) {}
    }
}

private final class FedRecordingTransport: TmuxControlTransport, @unchecked Sendable {
    static let startup = Data("%begin 1 1 0\n%end 1 1 0\n%session-changed $42 main\n".utf8)

    let receivedBytes: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private let lock = NSLock()
    private var fed = 0

    var fedTotal: Int { lock.withLock { fed } }

    init() {
        var captured: AsyncThrowingStream<Data, Error>.Continuation?
        receivedBytes = AsyncThrowingStream { captured = $0 }
        continuation = captured!
    }

    func yield(_ data: Data) { continuation.yield(data) }

    func start(initialViewport: TmuxControlViewport?) async throws {
        continuation.yield(Self.startup)
    }

    func send(_ data: Data) async throws {
        if TmuxControlClientExit.isRequested(in: data) { continuation.finish() }
    }

    func close(disposition: TmuxControlTransportCloseDisposition) async {
        continuation.finish()
    }

    func fed(byteCount: Int) {
        lock.withLock { fed += byteCount }
    }
}
