import Foundation
import XCTest

@testable import VoiceMux

/// The session on screen keeps its connection probed at the shorter interval; whether it's shown reaches the
/// transport each time it changes, in order.
@MainActor
final class TmuxTerminalSessionVisibilityTests: XCTestCase {
    func testShowingAndHidingTheSessionReachesItsTransportInOrder() async throws {
        let runtime = try GhosttyKitRuntime()
        let transport = VisibilityRecordingTransport()
        let session = TmuxTerminalSession(
            app: runtime.appHandleForTesting,
            transport: transport,
            baseSurfaceConfig: { runtime.makeTmuxBaseSurfaceConfig() },
            paneViewTheme: { .voicemuxDark }
        )

        session.setSelected(false)
        session.setSelected(true)
        session.setSelected(false)
        session.setSelected(false)

        let deadline = ContinuousClock.now + .seconds(3)
        while await transport.shown.count < 3, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let shown = await transport.shown
        XCTAssertEqual(shown, [false, true, false], "an unchanged selection isn't sent again")
        await session.shutdown()
        withExtendedLifetime(runtime) {}
    }
}

private actor VisibilityRecordingTransport: TmuxControlTransport, TmuxControlTransportVisibility {
    nonisolated let receivedBytes: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private(set) var shown: [Bool] = []

    init() {
        var capturedContinuation: AsyncThrowingStream<Data, Error>.Continuation?
        receivedBytes = AsyncThrowingStream { capturedContinuation = $0 }
        continuation = capturedContinuation!
    }

    func start(initialViewport: TmuxControlViewport?) async throws {}

    func send(_ data: Data) async throws {}

    func close(disposition: TmuxControlTransportCloseDisposition) async {
        continuation.finish()
    }

    func setServesShownSession(_ shown: Bool) async {
        self.shown.append(shown)
    }
}
