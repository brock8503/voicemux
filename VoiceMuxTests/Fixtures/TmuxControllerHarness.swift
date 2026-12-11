import Foundation
import XCTest

@testable import VoiceMux

/// Shared harness for tests that drive a `TmuxSessionController` through a
/// hydrated control-mode attach and inspect what it writes.
@MainActor
class TmuxControllerTestCase: XCTestCase {
    /// The tmux server and session every harness controller attaches to, unless a test says otherwise.
    static let server = TmuxServerIdentity(serverPID: 100, sessionID: 42, sessionCreated: 1_765_000_000)

    struct ReadyControllerHarness {
        let runtime: GhosttyKitRuntime
        let controller: TmuxSessionController
        let recorder: ControllerOutboundRecorder
        let nextCommandNumber: Int
    }

    struct HydratingControllerHarness {
        let runtime: GhosttyKitRuntime
        let controller: TmuxSessionController
        let recorder: ControllerOutboundRecorder
        let firstHydrationCommandNumber: Int
        let hydrationCommandCount: Int
        /// The hydration's commands, in the order tmux answers them.
        let hydrationCommands: [String]
    }

    /// With an owner, the attach also reads every window's zoom mark, which
    /// tmux answers with `zoomMarks`.
    func readyController(
        listWindowsBody: String,
        expectedPaneCount: Int,
        callbacks: TmuxSessionController.Callbacks = .init(),
        zoomOwner: TmuxZoomOwner? = nil,
        zoomMarks: String = "",
        kittyImageSource: TmuxSessionController? = nil,
        kittyImageKeeping: TmuxSessionController.KittyImageKeeping? = nil,
        serverIdentity: TmuxServerIdentity? = TmuxControllerTestCase.server,
        renderHoldTimeout: DispatchTimeInterval = TmuxSessionController.defaultRenderHoldTimeout,
        kittyDonorHoldLimit: DispatchTimeInterval = TmuxSessionController.defaultKittyDonorHoldLimit
    ) async throws -> ReadyControllerHarness {
        let harness = try await hydratingController(
            listWindowsBody: listWindowsBody,
            expectedPaneCount: expectedPaneCount,
            callbacks: callbacks,
            zoomOwner: zoomOwner,
            kittyImageSource: kittyImageSource,
            kittyImageKeeping: kittyImageKeeping,
            serverIdentity: serverIdentity,
            renderHoldTimeout: renderHoldTimeout,
            kittyDonorHoldLimit: kittyDonorHoldLimit
        )
        let hydration = harness.hydrationCommands.enumerated()
            .map { index, command in
                let number = harness.firstHydrationCommandNumber + index
                let body = command == TmuxZoomOwner.marksQuery ? zoomMarks : ""
                return "%begin \(number) \(number) 1\n\(body)%end \(number) \(number) 1\n"
            }
            .joined()
        harness.controller.pump(Data(hydration.utf8))
        await drain(harness.controller)
        XCTAssertTrue(harness.recorder.takeStrings().isEmpty)
        return ReadyControllerHarness(
            runtime: harness.runtime,
            controller: harness.controller,
            recorder: harness.recorder,
            nextCommandNumber: harness.firstHydrationCommandNumber
                + harness.hydrationCommandCount
        )
    }

    func hydratingController(
        listWindowsBody: String,
        expectedPaneCount: Int,
        callbacks: TmuxSessionController.Callbacks = .init(),
        zoomOwner: TmuxZoomOwner? = nil,
        kittyImageSource: TmuxSessionController? = nil,
        kittyImageKeeping: TmuxSessionController.KittyImageKeeping? = nil,
        serverIdentity: TmuxServerIdentity? = TmuxControllerTestCase.server,
        renderHoldTimeout: DispatchTimeInterval = TmuxSessionController.defaultRenderHoldTimeout,
        kittyDonorHoldLimit: DispatchTimeInterval = TmuxSessionController.defaultKittyDonorHoldLimit,
        beforeStart: () async -> Void = {}
    ) async throws -> HydratingControllerHarness {
        let runtime = try GhosttyKitRuntime()
        let recorder = ControllerOutboundRecorder()
        let controller = TmuxSessionController(
            callbacks: callbacks,
            zoomOwner: zoomOwner,
            kittyImageSource: kittyImageSource,
            kittyImageKeeping: kittyImageKeeping,
            renderHoldTimeout: renderHoldTimeout,
            kittyDonorHoldLimit: kittyDonorHoldLimit
        )
        addTeardownBlock {
            await withCheckedContinuation { continuation in
                controller.shutdown { continuation.resume() }
            }
        }
        controller.setOutboundSink { recorder.append($0) }
        await drain(controller)
        await beforeStart()
        try await withCheckedThrowingContinuation { continuation in
            controller.start(initialSize: .init(cols: 83, rows: 44), serverIdentity: serverIdentity) { result in
                continuation.resume(with: result)
            }
        }
        controller.pump(Data(
            "%begin 1 1 0\n%end 1 1 0\n%session-changed $42 main\n".utf8
        ))
        await drain(controller)
        XCTAssertEqual(
            recorder.takeStrings(),
            [
                "display-message -p '#{version}'\n"
                    + "refresh-client -C 83x44\n"
                    + "list-windows -F '#{session_id} #{window_id} #{window_active} #{pane_id} #{window_width} #{window_height} #{window_layout} #{window_visible_layout} #{window_name}'\n"
            ]
        )
        controller.pump(Data(
            ("%begin 2 2 1\n3.1\n%end 2 2 1\n"
                + "%begin 3 3 1\n%end 3 3 1\n"
                + "%begin 4 4 1\n\(listWindowsBody)%end 4 4 1\n").utf8
        ))
        await drain(controller)
        let hydrationWrites = recorder.takeStrings()
        let hydrationCommands = hydrationWrites.joined()
            .split(separator: "\n")
            .flatMap { $0.components(separatedBy: " ; ") }
        XCTAssertEqual(
            hydrationCommands.filter { $0 != TmuxZoomOwner.marksQuery }.count,
            1 + expectedPaneCount * 4,
            "hydration must use one pane-state scan and four captures per pane"
        )
        let firstHydrationCommandNumber = 5
        return HydratingControllerHarness(
            runtime: runtime,
            controller: controller,
            recorder: recorder,
            firstHydrationCommandNumber: firstHydrationCommandNumber,
            hydrationCommandCount: hydrationCommands.count,
            hydrationCommands: hydrationCommands
        )
    }

    func responseBlock(commandNumber: inout Int) -> String {
        defer { commandNumber += 1 }
        return "%begin \(commandNumber) \(commandNumber) 1\n"
            + "%end \(commandNumber) \(commandNumber) 1\n"
    }

    /// The tmux client samples every pane around `refresh-client -C` so it
    /// can repeat tmux's resize of each pane.
    static func clientResize(cols: Int, rows: Int) -> String {
        let sample = "list-panes -s -F '#{pane_id};#{pane_width};#{pane_height};"
            + "#{cursor_x};#{cursor_y};#{history_size};#{alternate_on};"
            + "#{?#{||:#{&&:#{window_zoomed_flag},#{pane_active}},#{&&:#{pane_at_top},#{pane_at_left}}},"
            + "#{window_layout};#{?window_zoomed_flag,#{window_visible_layout},},;}'"
        return "\(sample) ; refresh-client -C \(cols)x\(rows) ; \(sample)\n"
    }

    /// The tmux client recaptures a shown pane that something other than its
    /// own client resize resized. The fixtures report tmux 3.1, which can't
    /// pause a pane, so the snapshot group goes out directly.
    static func paneRecapture(_ paneID: Int) -> String {
        "display-message -p -t %\(paneID) -F '#{pane_id};#{pane_width};#{pane_height};"
            + "#{cursor_x};#{cursor_y};#{cursor_flag};#{cursor_shape};#{cursor_colour};"
            + "#{cursor_blinking};#{alternate_on};#{alternate_saved_x};#{alternate_saved_y};"
            + "#{insert_flag};#{wrap_flag};#{keypad_flag};#{keypad_cursor_flag};#{origin_flag};"
            + "#{mouse_all_flag};#{mouse_button_flag};#{mouse_standard_flag};#{mouse_utf8_flag};"
            + "#{mouse_sgr_flag};#{history_size};"
            + "#{scroll_region_upper};#{scroll_region_lower};#{pane_tabs};"
            + "#{pane_current_command};#{pane_current_path}'"
            + " ; capture-pane -p -e -N -q -S -\(TmuxSessionController.historyLineLimit) -E -1 -t %\(paneID)"
            + " ; capture-pane -p -e -N -a -q -t %\(paneID)"
            + " ; capture-pane -p -e -N -q -t %\(paneID)"
            + " ; capture-pane -p -P -C -t %\(paneID)\n"
    }

    /// A switch to another pane of a zoomed window: the select, and the arriving pane's recapture in the same write,
    /// which tmux answers with the select's reply and then the recapture's `paneRecaptureMembers`.
    static func zoomedSwitch(_ paneID: Int) -> String {
        "select-pane -Z -t %\(paneID)\n" + paneRecapture(paneID)
    }

    static let paneRecaptureMembers = 5

    /// Empty replies for each command of `count` command groups' members.
    func responseBlocks(count: Int, commandNumber: inout Int) -> String {
        var blocks = ""
        for _ in 0..<count { blocks += responseBlock(commandNumber: &commandNumber) }
        return blocks
    }

    func responseBlock(
        commandNumber: inout Int,
        body: String
    ) -> String {
        defer { commandNumber += 1 }
        return "%begin \(commandNumber) \(commandNumber) 1\n"
            + body
            + "%end \(commandNumber) \(commandNumber) 1\n"
    }

    func assertCommandWrite(
        _ writes: [String],
        command: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(writes, [command + "\n"], file: file, line: line)
    }

    func errorBlock(commandNumber: inout Int, body: String) -> String {
        defer { commandNumber += 1 }
        return "%begin \(commandNumber) \(commandNumber) 1\n"
            + "\(body)\n"
            + "%error \(commandNumber) \(commandNumber) 1\n"
    }

    func drain(_ controller: TmuxSessionController) async {
        await withCheckedContinuation { continuation in
            controller.queue.async { continuation.resume() }
        }
    }

    func shutDown(_ controller: TmuxSessionController) async {
        await withCheckedContinuation { continuation in
            controller.shutdown { continuation.resume() }
        }
    }

    func waitUntil(
        _ failureMessage: String,
        timeout: Duration = .seconds(2),
        condition: () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail(failureMessage)
    }

    static let threePaneZoomedWindow = windowRecord(
        id: 0,
        active: true,
        paneID: 0,
        layout: "85ff,83x44,0,0{27x44,0,0,0,27x44,28,0,1,27x44,56,0,2}",
        visibleLayout: "b7dd,83x44,0,0,0",
        name: "window-0"
    )

    /// A window as `list-windows` reports it. An unzoomed window shows its whole layout, which is the default for
    /// `visibleLayout`.
    static func windowRecord(
        id: Int,
        active: Bool,
        paneID: Int,
        layout: String,
        visibleLayout: String? = nil,
        name: String
    ) -> String {
        "$42 @\(id) \(active ? 1 : 0) %\(paneID) 83 44 "
            + "\(layout) \(visibleLayout ?? layout) \(name)\n"
    }
}

final class ControllerOutboundRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var writes: [Data] = []

    func append(_ data: Data) {
        lock.withLock { writes.append(data) }
    }

    var hasWrites: Bool {
        lock.withLock { !writes.isEmpty }
    }

    func takeStrings() -> [String] {
        lock.withLock {
            defer { writes.removeAll() }
            return writes.map { String(decoding: $0, as: UTF8.self) }
        }
    }
}

struct HarnessTimeout: Error, CustomStringConvertible {
    let timeout: Duration
    var description: String { "operation did not finish within \(timeout)" }
}

/// Awaits `operation`, throwing `HarnessTimeout` if it hasn't finished in
/// `timeout`, so a reply that never resumes fails the test instead of hanging
/// it. The operation keeps running after a timeout; it is only abandoned.
func withTimeout<T: Sendable>(
    _ timeout: Duration = .seconds(2),
    _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    let gate = ResumeOnceGate<T>()
    return try await withCheckedThrowingContinuation { continuation in
        gate.install(continuation)
        Task {
            do { gate.resume(with: .success(try await operation())) } catch {
                gate.resume(with: .failure(error))
            }
        }
        Task {
            try? await Task.sleep(for: timeout)
            gate.resume(with: .failure(HarnessTimeout(timeout: timeout)))
        }
    }
}

private final class ResumeOnceGate<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    func install(_ continuation: CheckedContinuation<T, Error>) {
        lock.withLock { self.continuation = continuation }
    }

    func resume(with result: Result<T, Error>) {
        let pending = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(with: result)
    }
}
