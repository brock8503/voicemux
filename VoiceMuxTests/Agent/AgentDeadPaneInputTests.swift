import UIKit
import XCTest
@testable import VoiceMux

/// Typing into a dead pane (its program exited, kept by remain-on-exit) says so. The live pass (2026-12-13) got
/// "tmux didn't take the text." from type_text and "Couldn't type the command into %3." from run_command.
@MainActor
final class AgentDeadPaneInputTests: XCTestCase {
    private let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
    private var fixtures: [RootModelFixture] = []
    static let deadMessage = "Pane %0's program has exited, so it takes no input. Close it with close_pane, start its "
        + "program again by running `tmux respawn-pane -t %0` in another pane with run_command, or use another pane."

    /// tmux refuses the pane's input (the paste's guard, an `if-shell` on pane_dead, takes its failing branch; a
    /// send-keys fails, unless `acceptsKeys`: tmux 3.8 takes send-keys to a dead pane and drops them) and answers
    /// `#{pane_dead}` with `dead`.
    static func transport(dead: String, acceptsKeys: Bool = false) -> ScriptedTmuxServerTransport {
        ScriptedTmuxServerTransport { line in
            if line.hasPrefix("if-shell") || (!acceptsKeys && line.hasPrefix("send-keys")) {
                return .error("no input to this pane")
            }
            if line.contains("#{pane_dead}") { return .body(dead) }
            if line.hasPrefix("list-windows -F '#{window_id} #{window_index}'") { return .body("@0 1") }
            if line.contains("#{pane_current_command}") { return .body("zsh") }
            return .body("")
        }
    }

    func makeControl(dead: String, acceptsKeys: Bool = false) async throws -> (VoiceMuxAppControl, UIWindow) {
        try await makeControl(transport: Self.transport(dead: dead, acceptsKeys: acceptsKeys))
    }

    func makeControl(transport: ScriptedTmuxServerTransport) async throws -> (VoiceMuxAppControl, UIWindow) {
        let fixture = makeRootModelFixture(servers: [server], tmuxTransport: { _ in transport }, tmuxSessions: ["main"])
        try await fixture.savePassword("demo-password", server.id)
        await fixture.model.load()
        fixtures.append(fixture)
        let control = VoiceMuxAppControl(model: fixture.model, loadShortcuts: { [] })
        try await control.openSession(server: "Build Host", session: "main")
        return (control, try await showPane(of: fixture.model))
    }

    /// Puts pane 0 in a window, so it has an input surface.
    private func showPane(of model: VoiceMuxRootModel) async throws -> UIWindow {
        let session = try XCTUnwrap(model.activeSessions.first)
        guard case .tmux(let tmuxModel) = model.terminalRuntime(for: session) else {
            XCTFail("expected a tmux runtime")
            throw CancellationError()
        }
        tmuxModel.terminalScreenAdapter.prepareInitialViewport(
            size: CGSize(width: 390, height: 600), scale: UIScreen.main.scale
        )
        for _ in 0..<200 where tmuxModel.session?.surfacesByPaneID[0] == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let pane = try XCTUnwrap(tmuxModel.session?.surfacesByPaneID[0], "the pane was never loaded")
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        let viewController = UIViewController()
        window.rootViewController = viewController
        viewController.view.addSubview(pane.renderer.view)
        window.isHidden = false
        for _ in 0..<200 where tmuxModel.terminalScreenAdapter.inputSurfaceID(forPane: 0) == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        return window
    }

    func failure(of body: () async throws -> Void) async -> AgentControlError? {
        do {
            try await body()
            return nil
        } catch {
            return error as? AgentControlError
        }
    }

    func testTypingIntoADeadPaneSaysItsProgramExited() async throws {
        let (control, window) = try await makeControl(dead: "1")
        defer { window.isHidden = true }
        let error = await failure { try await control.typeText("hello", submit: false, pane: "%0") }
        XCTAssertEqual(error, .failed(Self.deadMessage))
    }

    func testRunningInADeadPaneSaysItsProgramExited() async throws {
        let (control, window) = try await makeControl(dead: "1")
        defer { window.isHidden = true }
        let error = await failure { _ = try await control.runCommand("echo x", pane: "%0", budget: .seconds(115)) }
        XCTAssertEqual(error, .failed(Self.deadMessage))
    }

    func testALivePaneThatRefusesKeepsTheOldWords() async throws {
        let (control, window) = try await makeControl(dead: "0")
        defer { window.isHidden = true }
        let typed = await failure { try await control.typeText("hello", submit: false, pane: "%0") }
        XCTAssertEqual(typed, .failed("tmux didn't take the text."))
        let ran = await failure { _ = try await control.runCommand("echo x", pane: "%0", budget: .seconds(115)) }
        XCTAssertEqual(ran, .failed("Couldn't type the command into %0."))
    }
}
