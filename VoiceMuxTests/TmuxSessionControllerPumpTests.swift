import Foundation
import XCTest

@testable import VoiceMux

/// What one chunk fed to `pump` tells main and sends tmux, in order: every scanner's callback, the feed's own
/// (topology, state), and the commands that follow it. Pins the order so a restructure of `pump` keeps it.
@MainActor
final class TmuxSessionControllerPumpTests: TmuxControllerTestCase {
    private static let esc = "\u{1b}"

    func testAChunkOfEveryKindTellsMainInOrder() async throws {
        let recorder = PumpRecorder()
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3,
            callbacks: recorder.callbacks
        )
        _ = harness.recorder.takeStrings()
        recorder.reset()

        let chunk = [
            #"%output %0 \033[2J\033[3J\033[H"#,
            #"%output %1 \033[?1049h\033[H\033[2J"# + (1...44).map { #"\033["# + "\($0)" + #";1Hrow"# }.joined(),
            "%window-pane-changed @0 %2",
            #"%output %2 hello"#,
            Self.kittyOutput(0, Self.passthrough("a=T,U=1,i=7,m=0", "AAAA")),
            "%sessions-changed",
            "%window-close @9",
            // The zoomed window's shown pane: a hidden one stays paused until it's shown.
            "%pause %0"
        ].joined(separator: "\n") + "\n"
        harness.controller.pump(Data(chunk.utf8))
        await drain(harness.controller)
        await mainTurn()
        XCTAssertEqual(recorder.events, Self.expectedEveryKind, "\(recorder.events)")
        XCTAssertEqual(recorder.queueEvents, ["kitty uploads 1"])
        let sent = harness.recorder.takeStrings().joined().split(separator: "\n").map { $0.prefix { $0 != " " } }
        XCTAssertEqual(sent, ["send-keys", "list-windows", "refresh-client", "display-message"], "the kitty reply, the "
            + "closed window's relist, the pause's continue and recapture")

        harness.controller.pump(Data("%continue %0\n".utf8))
        await drain(harness.controller)
        await mainTurn()
        // The switch's active pane can reach main on its own timer, around this chunk: it isn't the feed's.
        let events = recorder.events.filter { $0 != "active 2" }
        XCTAssertEqual(events, Self.expectedEveryKind + ["continued 0"], "\(recorder.events)")
    }

    /// A chunk the passthrough filter leaves nothing of, and one after shutdown, tell main nothing.
    func testAnEmptyChunkAndOneAfterShutdownTellMainNothing() async throws {
        let recorder = PumpRecorder()
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3,
            callbacks: recorder.callbacks
        )
        _ = harness.recorder.takeStrings()
        recorder.reset()
        harness.controller.pump(Data())
        await drain(harness.controller)
        await mainTurn()
        XCTAssertEqual(recorder.events, [])

        await shutDown(harness.controller)
        recorder.reset()
        harness.controller.pump(Data((#"%output %0 \033[2J\033[3J\033[H"# + "\n%sessions-changed\n").utf8))
        await drain(harness.controller)
        await mainTurn()
        XCTAssertEqual(recorder.events, [])
    }

    /// The alternate screen's clear and repaint, before the full clear; the switch's output; the pause; the sessions
    /// change; then what the feed itself brings (the active pane, the topology); then that the clear is fed.
    private static let expectedEveryKind = [
        "alternate clear 1", "repaint 1", "cleared 0", "switch output 2", "paused 0", "sessions changed", "active 0",
        "topology panes=3", "clear fed 0"
    ]

    private static func passthrough(_ keys: String, _ data: String) -> String {
        let command = "\(esc)_G\(keys);\(data)\(esc)\\"
        return "\(esc)Ptmux;" + command.replacingOccurrences(of: esc, with: esc + esc) + "\(esc)\\"
    }

    /// `text` in a pane's `%output`, as tmux escapes it.
    private static func kittyOutput(_ pane: Int, _ text: String) -> String {
        let escaped = text.unicodeScalars.map { scalar -> String in
            scalar.value < 0x20 || scalar == "\\" ? String(format: "\\%03o", scalar.value) : String(scalar)
        }.joined()
        return "%output %\(pane) \(escaped)"
    }

    private func mainTurn() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}

/// Every callback `pump` can reach, as one ordered list.
private final class PumpRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []

    private var recordedOnQueue: [String] = []

    /// What reached main, in order.
    var events: [String] { lock.withLock { recorded } }
    /// What the controller's queue called directly.
    var queueEvents: [String] { lock.withLock { recordedOnQueue } }

    func reset() { lock.withLock { recorded = []; recordedOnQueue = [] } }

    private func append(_ event: String) { lock.withLock { recorded.append(event) } }
    private func appendOnQueue(_ event: String) { lock.withLock { recordedOnQueue.append(event) } }

    var callbacks: TmuxSessionController.Callbacks {
        var callbacks = TmuxSessionController.Callbacks()
        callbacks.onState = { self.append("state \($0)") }
        callbacks.onTopology = { self.append("topology panes=\($0.panes.count)") }
        callbacks.onPaneRemoved = { self.append("removed \($0.rawValue)") }
        callbacks.onPaneCleared = { pane, _ in self.append("cleared \(pane.rawValue)") }
        callbacks.onPaneClearFed = { self.append("clear fed \($0.rawValue)") }
        callbacks.onPaneClearedOnAlternateScreen = { self.append("alternate clear \($0.rawValue)") }
        callbacks.onPaneRepaintReachedBottom = { self.append("repaint \($0.rawValue)") }
        callbacks.onPanePaused = { self.append("paused \($0.rawValue)") }
        callbacks.onPaneContinued = { self.append("continued \($0.rawValue)") }
        callbacks.onPaneSwitchOutput = { self.append("switch output \($0.rawValue)") }
        callbacks.onKittyUploads = { self.appendOnQueue("kitty uploads \($0.count)") }
        callbacks.onSessionsChanged = { self.append("sessions changed") }
        callbacks.onActivePaneChanged = { self.append("active \($0.rawValue)") }
        return callbacks
    }
}
