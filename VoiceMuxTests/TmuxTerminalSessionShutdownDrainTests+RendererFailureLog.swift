import XCTest

@testable import VoiceMux

/// Two resumes in UI tests never reached input.ready: main hung for good. A renderer swap after a GPU failure frees
/// the old surface on main and waits for its render thread, so the app log must say when a renderer failed for the
/// main thread stall watch's stacks to be read against it.
extension TmuxTerminalSessionShutdownDrainTests {
    func testARendererFailureIsLoggedWithItsPane() async throws {
        let (fixture, _) = try await makeGridFixture()
        defer { fixture.window.isHidden = true }
        let settings = VoiceMuxLogSettings.shared
        let wasDetailed = settings.isDetailed
        settings.setDetailed(true)
        defer { settings.setDetailed(wasDetailed) }
        let store = VoiceMuxLogger.shared.store
        store.clear()

        fixture.surface.renderer.reportRendererFailure()

        store.flush()
        let lines = store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
            .split(separator: "\n").map(String.init)
        let failed = lines.filter { $0.contains(" terminal pane.rendererFailed ") }
        XCTAssertEqual(failed.count, 1, "\(lines)")
        XCTAssertTrue(failed.first?.contains("pane=") ?? false, "\(failed)")
        await fixture.session.shutdown()
    }
}
