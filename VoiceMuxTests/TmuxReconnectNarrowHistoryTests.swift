import Foundation
import UIKit
import XCTest

@testable import VoiceMux

/// A pane whose oldest history is narrow diff rows (a split it once sat in) and whose screen is wide text. After a
/// long background another client owns the window's size, so the reconnect attaches wide and then takes the phone's
/// width back: the mirror is reflowed and recaptured, and none of the old history may be left in the rows it shows.
@MainActor
final class TmuxReconnectNarrowHistoryTests: XCTestCase {
    static let historyRows = 2_728
    static let marker = "-mage"

    static func history() -> String {
        (0..<historyRows).map { index in
            if index >= 400 {
                return "\u{1b}[1mwide history \(index) \u{1b}[0m" + String(repeating: "w", count: 60)
            }
            let gutter = index % 7 == 0 ? "\u{1b}[31m    \(10 + index % 90)\u{1b}[0m " : "       "
            return gutter + "\u{1b}[31m-\u{1b}[0m\u{1b}[48;5;52mmage\u{1b}[0m"
        }.joined(separator: "\n") + "\n"
    }

    static func screen(rows: Int) -> String {
        (0..<rows).map { "Row \($0) That's 5 limits, and lint passes" }.joined(separator: "\n") + "\n"
    }

    static func layout(_ columns: Int, _ rows: Int) -> String {
        let body = "\(columns)x\(rows),0,0,0"
        return SimulatedTmuxServer.checksum(body) + "," + body
    }

    static func paneState(columns: Int, rows: Int) -> String {
        "%0;\(columns);\(rows);0;\(rows - 1);1;;;;0;4294967295;4294967295;0;1;0;0;0;0;0;0;0;0;"
            + "\(historyRows);0;\(rows - 1);8,16;claude;/tmp\n"
    }

    func testAReconnectThatAttachesWideThenNarrowShowsNoneOfTheNarrowHistory() async throws {
        let runtime = try GhosttyKitRuntime()
        let recorder = ControllerOutboundRecorder()
        let session = try await startedSession(runtime, recorder: recorder)
        let wide = Self.layout(120, 44)
        session.controller.pump(Data((
            "%begin 2 2 1\n3.1\n%end 2 2 1\n%begin 3 3 1\n%end 3 3 1\n"
                + "%begin 4 4 1\n$42 @0 1 %0 120 44 \(wide) \(wide) test\n%end 4 4 1\n"
        ).utf8))
        await drain(session.controller)
        _ = recorder.takeStrings()
        let bodies = [Self.paneState(columns: 120, rows: 44), Self.history(), "", Self.screen(rows: 44), ""]
        session.controller.pump(Data(replies(bodies, from: 5).utf8))
        for _ in 0..<3 { await drain(session.controller) }

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        defer { window.isHidden = true }
        let managed = try await mountedSurface(session, in: window)
        try assertClean(managed, "after the wide attach")

        // The phone's width comes back: tmux reflows the pane and says so.
        let narrow = Self.layout(40, 44)
        _ = recorder.takeStrings()
        session.controller.pump(Data("%layout-change @0 \(narrow) \(narrow) *\n".utf8))
        for _ in 0..<3 { await drain(session.controller) }
        try assertClean(managed, "after the reflow")

        let commands = recorder.takeStrings().joined().split(separator: "\n")
            .flatMap { $0.components(separatedBy: " ; ") }
        XCTAssertTrue(commands.contains { $0.contains("capture-pane") }, "no recapture: \(commands)")
        XCTAssertLessThanOrEqual(managed.readViewportRowsForTesting()?.map(\.count).max() ?? 0, 40, "not reflowed")
        session.controller.pump(Data(replies(commands.map(Self.narrowAnswer), from: 10).utf8))
        for _ in 0..<3 { await drain(session.controller) }
        try assertClean(managed, "after the recapture \(commands)")
        XCTAssertTrue(try XCTUnwrap(managed.readViewportRowsForTesting()).contains { $0.hasPrefix("Row 43 ") })
    }

    /// tmux's answer to one command of the recapture after the reflow to 40 columns.
    private static func narrowAnswer(_ command: String) -> String {
        if command.hasPrefix("list-panes") || command.hasPrefix("display-message") {
            return paneState(columns: 40, rows: 44)
        }
        if command.contains(" -E -1 ") { return history() }
        if command.contains("capture-pane"), !command.contains(" -a "), !command.contains(" -P ") {
            return screen(rows: 44)
        }
        return ""
    }

    /// A session at 40 columns, started and greeted by tmux, its outbound commands kept by `recorder`.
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
            session.controller.start(initialSize: .init(cols: 40, rows: 44)) { continuation.resume(with: $0) }
        }
        addTeardownBlock { await session.shutdown() }
        session.controller.pump(Data("%begin 1 1 0\n%end 1 1 0\n%session-changed $42 main\n".utf8))
        await drain(session.controller)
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

    private func assertClean(_ managed: GhosttyManagedSurface, _ when: String) throws {
        managed.terminalDidChange()
        let rows = try XCTUnwrap(managed.readViewportRowsForTesting())
        XCTAssertFalse(rows.contains { $0.contains(Self.marker) }, "\(when):\n" + rows.joined(separator: "\n"))
    }

    private func replies(_ bodies: [String], from first: Int) -> String {
        bodies.enumerated().map { index, body in
            let number = first + index
            return "%begin \(number) \(number) 1\n\(body)%end \(number) \(number) 1\n"
        }.joined()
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
