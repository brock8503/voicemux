import Foundation
import UIKit
import XCTest

@testable import VoiceMux

/// tmux 3.8 can send a pane's output that is newer than its first hydration's capture before the capture's reply
/// while a non-control client is attached. That output isn't in the snapshot, so it must show after it: dropped, it
/// leaves the pane's grid behind tmux's until the program draws again (the dirty pane after a reconnect).
@MainActor
final class TmuxHydrationNewerOutputTests: XCTestCase {
    static let columns = 40
    static let rows = 20
    static let cursorRow = 5
    static let historyRows = 30

    static func layout() -> String {
        let body = "\(columns)x\(rows),0,0,0"
        return SimulatedTmuxServer.checksum(body) + "," + body
    }

    /// The pane's state: the cursor at the start of the row under "shown 4".
    static func paneState() -> String {
        "%0;\(columns);\(rows);0;\(cursorRow);1;;;;0;4294967295;4294967295;0;1;0;0;0;0;0;0;0;0;"
            + "\(historyRows);0;\(rows - 1);8,16;claude;/tmp\n"
    }

    static func screen() -> String {
        (0..<rows).map { $0 < cursorRow ? "shown \($0)" : "" }.joined(separator: "\n") + "\n"
    }

    /// tmux's answer to one of the attach's commands.
    static func answer(_ command: String) -> String {
        if command.hasPrefix("list-panes") || command.hasPrefix("display-message") { return paneState() }
        guard command.contains("capture-pane"), !command.contains(" -a "), !command.contains(" -P ") else { return "" }
        if command.contains(" -E -1 ") {
            return (0..<historyRows).map { "history \($0)" }.joined(separator: "\n") + "\n"
        }
        return screen()
    }

    func testOutputNewerThanTheCaptureThatComesBeforeItsReplyShowsAfterTheSnapshot() async throws {
        let runtime = try GhosttyKitRuntime()
        let recorder = ControllerOutboundRecorder()
        let session = try await startedSession(runtime, recorder: recorder)
        let layout = Self.layout()
        session.controller.pump(Data((
            "%begin 2 2 1\n3.5a\n%end 2 2 1\n%begin 3 3 1\n%end 3 3 1\n"
                + "%begin 4 4 1\n$42 @0 1 %0 \(Self.columns) \(Self.rows) \(layout) \(layout) test\n%end 4 4 1\n"
        ).utf8))
        await drain(session.controller)

        // The kit sends some commands only after earlier replies: answer each in turn. Just before the pending
        // capture's reply comes output the program printed after the capture: it erases the cursor's row and
        // writes there.
        var pending = takeCommands(recorder)
        var commands: [String] = []
        var number = 5
        while !pending.isEmpty, number < 64 {
            let command = pending.removeFirst()
            commands.append(command)
            var stream = ""
            if command.contains("capture-pane"), command.contains(" -P ") {
                stream += "%output %0 \\015\\033[2KNEWER\n"
            }
            stream += "%begin \(number) \(number) 1\n\(Self.answer(command))%end \(number) \(number) 1\n"
            session.controller.pump(Data(stream.utf8))
            for _ in 0..<2 { await drain(session.controller) }
            pending += takeCommands(recorder)
            number += 1
        }
        XCTAssertTrue(commands.contains { $0.contains(" -P ") }, "no pending capture: \(commands)")

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        defer { window.isHidden = true }
        let managed = try await mountedSurface(session, in: window)
        managed.terminalDidChange()
        let rows = try XCTUnwrap(managed.readViewportRowsForTesting())
        let shown = try XCTUnwrap(rows.lastIndex { $0.hasPrefix("shown 4") }, "no snapshot: \(rows)")
        let newer = rows.firstIndex { $0.contains("NEWER") }
        XCTAssertEqual(newer, shown + 1, "the newer output isn't on the cursor's row: \(rows.suffix(24))")
    }

    /// A full clear the program printed after the capture, in its own chunk before the capture's reply, while the
    /// kit holds the pane's output for it: the clear scanner sees it as it comes, and main hears of it then, so the
    /// renderer's withheld wake (`TmuxClearWakeHolds`) goes before the reply. The snapshot and the clear come
    /// together with the reply, so the pane shows the clear's rows alone, and no wake is left withheld.
    func testAFullClearBeforeTheCapturesReplyShowsAloneAfterIt() async throws {
        let runtime = try GhosttyKitRuntime()
        let recorder = ControllerOutboundRecorder()
        let session = try await startedSession(runtime, recorder: recorder)
        let layout = Self.layout()
        session.controller.pump(Data((
            "%begin 2 2 1\n3.5a\n%end 2 2 1\n%begin 3 3 1\n%end 3 3 1\n"
                + "%begin 4 4 1\n$42 @0 1 %0 \(Self.columns) \(Self.rows) \(layout) \(layout) test\n%end 4 4 1\n"
        ).utf8))
        await drain(session.controller)

        var pending = takeCommands(recorder)
        var commands: [String] = []
        var withheldBeforeReply: Bool?
        var number = 5
        while !pending.isEmpty, number < 64 {
            let command = pending.removeFirst()
            commands.append(command)
            if command.contains("capture-pane"), command.contains(" -P ") {
                session.controller.pump(Data("%output %0 \\033[H\\033[2J\\033[3JAFTER CLEAR\n".utf8))
                for _ in 0..<3 { await drain(session.controller) }
                withheldBeforeReply = session.controller.queue.sync { !session.controller.clearWakeHolds.isEmpty }
            }
            let stream = "%begin \(number) \(number) 1\n\(Self.answer(command))%end \(number) \(number) 1\n"
            session.controller.pump(Data(stream.utf8))
            for _ in 0..<2 { await drain(session.controller) }
            pending += takeCommands(recorder)
            number += 1
        }
        XCTAssertTrue(commands.contains { $0.contains(" -P ") }, "no pending capture: \(commands)")
        XCTAssertEqual(withheldBeforeReply, false, "the clear's wake was still withheld when the reply came")

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        defer { window.isHidden = true }
        let managed = try await mountedSurface(session, in: window)
        managed.terminalDidChange()
        let rows = try XCTUnwrap(managed.readViewportRowsForTesting())
        XCTAssertTrue(rows.contains { $0.contains("AFTER CLEAR") }, "the clear's rows aren't shown: \(rows)")
        XCTAssertFalse(
            rows.contains { $0.hasPrefix("shown ") || $0.hasPrefix("history ") },
            "the snapshot shows past the clear: \(rows)"
        )
        XCTAssertTrue(session.controller.queue.sync { session.controller.clearWakeHolds.isEmpty })
    }

    private func takeCommands(_ recorder: ControllerOutboundRecorder) -> [String] {
        recorder.takeStrings().joined().split(separator: "\n").flatMap { $0.components(separatedBy: " ; ") }
    }

    /// A session at 40x20, started and greeted by tmux, its outbound commands kept by `recorder`.
    private func startedSession(
        _ runtime: GhosttyKitRuntime, recorder: ControllerOutboundRecorder
    ) async throws -> TmuxTerminalSession {
        let session = TmuxTerminalSession(
            app: runtime.appHandleForTesting,
            transport: DeterministicTmuxControlTransport(chunks: []),
            baseSurfaceConfig: { runtime.makeTmuxBaseSurfaceConfig() },
            paneViewTheme: { .voicemuxDark },
            createPaneSurface: { setup, controller, terminal, failure, completion in
                TmuxPaneSurface.create(
                    setup: setup, controller: controller, terminal: terminal, onRendererFailure: failure,
                    wrapFence: { $0 }, completion: completion
                )
            }
        )
        session.controller.setOutboundSink { recorder.append($0) }
        let measurement = try XCTUnwrap(runtime.measureTmuxViewportLayout(
            size: CGSize(width: 390, height: 600), scale: UIScreen.main.scale
        ))
        session.updateViewportMeasurement(measurement)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            session.controller.start(initialSize: .init(cols: UInt32(Self.columns), rows: UInt32(Self.rows))) {
                continuation.resume(with: $0)
            }
        }
        addTeardownBlock { await session.shutdown() }
        session.controller.pump(Data("%begin 1 1 0\n%end 1 1 0\n%session-changed $42 main\n".utf8))
        await drain(session.controller)
        _ = recorder.takeStrings()
        return session
    }

    /// Pane %0's surface, shown in `window` and ready to draw.
    private func mountedSurface(
        _ session: TmuxTerminalSession, in window: UIWindow
    ) async throws -> GhosttyManagedSurface {
        try await waitUntil { session.surfacesByPaneID[0] != nil }
        let surface = try XCTUnwrap(session.surfacesByPaneID[0])
        _ = surface.screenSurface(id: UUID())
        window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(surface.renderer.view)
        window.isHidden = false
        try await waitUntil { surface.renderer.presentation == .ready }
        return try XCTUnwrap(surface.renderer.managedSurface)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<150 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("timed out")
    }

    private func drain(_ controller: TmuxSessionController) async {
        await withCheckedContinuation { continuation in
            controller.queue.async { DispatchQueue.main.async { continuation.resume() } }
        }
    }
}
