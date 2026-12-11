import Foundation
import XCTest

@testable import VoiceMux

/// The screen lays its terminal out a row of the measured cell height below its top bar, so its first measurement,
/// taken before it had that height, is rows taller than the terminal it lays out next. The attach goes at the next
/// size; attached at the first, it sent tmux a second size just after ready, which paused and recaptured every pane.
@MainActor
final class TmuxScreenModelFirstMeasurementTests: XCTestCase {
    func testTheAttachGoesAtTheSizeLaidOutAfterTheFirstMeasurement() async throws {
        let transport = StartRecordingTransport()
        let model = makeModel(transport)
        model.terminalScreenAdapter.prepareInitialViewport(size: CGSize(width: 420, height: 756), scale: 3)
        try await Task.sleep(for: .milliseconds(50))
        let startedAtFirst = await transport.startedViewports()
        XCTAssertEqual(startedAtFirst, [], "the attach went at the first measurement")

        model.terminalScreenAdapter.prepareInitialViewport(size: CGSize(width: 420, height: 690), scale: 3)
        try await waitUntil("the attach never went") { await !transport.startedViewports().isEmpty }
        let started = await transport.startedViewports()
        XCTAssertEqual(started.map(\.pixelHeight), [2070], "the attach didn't go once, at the laid-out size")
        await model.stop()
    }

    func testAFirstMeasurementWithNoOtherAttachesAtIt() async throws {
        let transport = StartRecordingTransport()
        let model = makeModel(transport)
        model.terminalScreenAdapter.prepareInitialViewport(size: CGSize(width: 420, height: 756), scale: 3)
        try await waitUntil("the attach never went") { await !transport.startedViewports().isEmpty }
        let started = await transport.startedViewports()
        XCTAssertEqual(started.map(\.pixelHeight), [2268])
        await model.stop()
    }

    private func makeModel(_ transport: StartRecordingTransport) -> TmuxScreenModel {
        let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
        let target = SessionTarget(
            server: server,
            workspace: SavedWorkspace(serverID: server.id, sessionName: "base"),
            sshAuth: .password(
                username: server.username, password: "secret", identityID: server.identityID,
                displayLabel: server.displayName
            ),
            terminalSettings: .default
        )
        let model = TmuxScreenModel(
            target: target,
            sessionInstanceID: UUID(),
            transportFactory: { _ in transport },
            onRuntimeStateChange: { _ in }
        )
        model.tallScreenEnabled = false
        return model
    }

    private func waitUntil(_ message: String, condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail(message)
    }
}

private actor StartRecordingTransport: TmuxControlTransport {
    nonisolated let receivedBytes: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private var viewports: [TmuxControlViewport] = []

    init() {
        (receivedBytes, continuation) = AsyncThrowingStream.makeStream()
    }

    func start(initialViewport: TmuxControlViewport?) async throws {
        if let initialViewport { viewports.append(initialViewport) }
    }

    func send(_ data: Data) async throws {
        if TmuxControlClientExit.isRequested(in: data) { continuation.finish() }
    }

    func close(disposition: TmuxControlTransportCloseDisposition) async {
        continuation.finish()
    }

    func startedViewports() -> [TmuxControlViewport] { viewports }
}
