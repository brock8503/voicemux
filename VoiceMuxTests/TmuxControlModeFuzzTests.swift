import Foundation
import XCTest

@testable import VoiceMux

/// Malformed control-mode input, fed to a ready controller as a broken or hostile server might send it: the
/// client must not crash or hang on it, and no part of it may reach the log. Each payload carries `marker`, which
/// the log must never hold.
@MainActor
final class TmuxControlModeFuzzTests: TmuxControllerTestCase {
    static let marker = "FUZZCONTENT-9d1e"
    static let onePane = windowRecord(
        id: 0, active: true, paneID: 0, layout: "b7dd,83x44,0,0,0", visibleLayout: "b7dd,83x44,0,0,0",
        name: "window-0"
    )

    override func setUp() async throws {
        try await super.setUp()
        VoiceMuxLogger.shared.store.clear()
    }

    func testTruncatedAndUnmatchedBlocks() async throws {
        try await assertSurvives("%begin 900 900 0\nhalf a reply \(Self.marker)\n%output %0 after\n")
        try await assertSurvives("%end 901 901 1\n%end 5 5 1\n%error 902 902 1\n")
        try await assertSurvives("%begin 903 903 0\n%begin 904 904 0\n\(Self.marker)\n%end 904 904 0\n")
    }

    /// tmux writes `%begin` only with three numbers, and a block only in answer to a command it was sent; other
    /// blocks may end the session, as long as it ends cleanly.
    func testMalformedOrUnaskedForBlocks() async throws {
        try await assertSurvives("%begin\n%end\n", ending: nil)
        try await assertSurvives("%begin x y z \(Self.marker)\n", ending: nil)
        try await assertSurvives("%begin 1 1 1 \(Self.marker)\n", ending: nil)
        try await assertSurvives("%begin 905 905 1\n\(Self.marker)\n%end 905 905 1\n", ending: nil)
    }

    func testOutputWithBadEscapes() async throws {
        try await assertSurvives("%output %0 \\9\\99\\777\\\\\\ \(Self.marker)\\\n")
        try await assertSurvives("%output %0 \\")
        try await assertSurvives("%output %0 \\0\\00\\000\\1234\n%output %999 \(Self.marker)\n%output 0 x\n")
        try await assertSurvives("%extended-output %0 18446744073709551616 : \(Self.marker)\n")
    }

    /// tmux passes a pane's bytes from 0x80 up through unescaped and splits output where its reads end, so a
    /// binary file or a character cut in two reaches the parser as is.
    func testRawBytesInOutputNotificationsAndBlocks() async throws {
        var bytes = Data("%output %0 \(Self.marker) ".utf8)
        bytes.append(contentsOf: [0xFF, 0xFE, 0xC3, 0x28, 0x80, 0xBF, 0xE2, 0x82, 0x00, 0x7F, 0x1B, 0x07, 0x0A])
        bytes.append(contentsOf: Array("%output %0 hi ".utf8) + [0xF0, 0x9F, 0x0A])
        bytes.append(contentsOf: Array("%output %0 ".utf8) + [0x98, 0x80, 0x0A])
        bytes.append(contentsOf: Array("%window-renamed @0 caf".utf8) + [0xC3, 0xA9, 0xFF, 0x0A])
        bytes.append(contentsOf: Array("%\u{00e9}vent \(Self.marker)\n".utf8))
        bytes.append(contentsOf: Array("%begin 906 906 0\n".utf8) + [0xFF, 0xC3, 0x28, 0x0A] + Array("%end 906 906 0\n".utf8))
        try await assertSurvives(bytes)
    }

    func testLongLines() async throws {
        let long = String(repeating: "a", count: 262_144)
        try await assertSurvives("%output %0 \(long)\(Self.marker)\n", within: .seconds(20))
        try await assertSurvives("%begin 907 907 0\n\(long)\(Self.marker)\n%end 907 907 0\n", within: .seconds(20))
    }

    /// The parser holds at most 1 MB of a line or a block. tmux never sends an output line that long (it splits a
    /// pane's output into lines of a few KB), but if a server does, the line is dropped and the pane recaptured: the
    /// session stays up. An unasked-for block that long may still end it, cleanly.
    func testAMegabyte() async throws {
        let megabyte = String(repeating: "a", count: 1_048_576)
        try await assertSurvives("%output %0 \(megabyte)\(Self.marker)\n", within: .seconds(20))
        try await assertSurvives("%begin 908 908 0\n\(megabyte)\(Self.marker)\n%end 908 908 0\n",
                                 within: .seconds(20), ending: nil)
    }

    /// The dropped line's bytes never reach the pane, so its screen is fetched again from tmux.
    func testAMegabyteOutputLineRecapturesItsPane() async throws {
        let harness = try await readyController(listWindowsBody: Self.onePane, expectedPaneCount: 1)
        harness.controller.pump(Data("%output %0 \(String(repeating: "a", count: 1_048_576))\n".utf8))
        await drain(harness.controller)
        let sent = harness.recorder.takeStrings().joined()
        XCTAssertTrue(sent.contains("capture-pane") && sent.contains("%0"), "no recapture of %0: \(sent)")
    }

    /// Control mode puts everything in a notification or a block, so a line that doesn't start with % (text, a
    /// NUL) means the stream isn't tmux's; the session may end, cleanly.
    func testAStrayLine() async throws {
        try await assertSurvives("not control mode \(Self.marker)\n", ending: nil)
        try await assertSurvives(Data([0x00, 0x00, 0x0A]), label: "a NUL line", ending: nil)
    }

    func testUnknownNotifications() async throws {
        try await assertSurvives(
            "%frobnicate \(Self.marker)\n%\n%%\n%unknown-notification-name-that-goes-on 1 2 3\n"
                + "%window-renamed @999 \(Self.marker)\n%layout-change @0 garbage\n%session-changed\n"
        )
    }

    func testExitInTheMiddleOfACommand() async throws {
        try await assertSurvives("%begin 909 909 1\nsome reply \(Self.marker)\n%exit\n", ending: nil)
        try await assertSurvives("%begin 910 910 1\n%exit \(Self.marker)\n%end 910 910 1\n", ending: nil)
    }

    /// tmux on an exec channel, with no pty, ends lines with LF alone; CRLF notifications still get through, and a
    /// CRLF block may end the session, cleanly.
    func testCRLFLineEndings() async throws {
        try await assertSurvives("%session-changed $42 main\r\n%output %0 hi \(Self.marker)\r\n")
        try await assertSurvives("%begin 911 911 0\r\n%end 911 911 0\r\n", ending: nil)
    }

    /// Random streams built from control-mode fragments and noise, cut at random places. The seed is in the
    /// failure message, so a failing stream can be replayed.
    func testSeededRandomStreams() async throws {
        for seed in UInt64(1)...16 {
            var random = SplitMix64(seed: seed)
            var stream = Data()
            for _ in 0..<60 { stream.append(Self.fragment(&random)) }
            var chunks: [Data] = []
            var start = 0
            while start < stream.count {
                let end = min(stream.count, start + 1 + Int(random.next() % 512))
                chunks.append(stream.subdata(in: start..<end))
                start = end
            }
            try await assertSurvives(chunks, label: "seed \(seed)", ending: nil)
        }
    }



    // MARK: Helpers

    private func assertSurvives(
        _ text: String,
        within limit: Duration = .seconds(5),
        ending: Bool? = false,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        try await assertSurvives([Data(text.utf8)], label: String(text.prefix(60)), within: limit,
                                 ending: ending, file: file, line: line)
    }

    private func assertSurvives(
        _ bytes: Data,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        try await assertSurvives([bytes], label: "\(bytes.count) bytes", file: file, line: line)
    }

    private func assertSurvives(
        _ bytes: Data,
        label: String,
        ending: Bool?,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        try await assertSurvives([bytes], label: label, ending: ending, file: file, line: line)
    }

    /// Feeds `chunks` to a ready controller and checks it gets through them within `limit`, that the session
    /// ended or stayed up as `ending` says (nil: either), and that nothing of the input reached the log.
    private func assertSurvives(
        _ chunks: [Data],
        label: String,
        within limit: Duration = .seconds(5),
        ending: Bool? = false,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let states = FuzzStateRecorder()
        let harness = try await readyController(
            listWindowsBody: Self.onePane,
            expectedPaneCount: 1,
            callbacks: .init(onState: { states.append($0) })
        )
        for chunk in chunks { harness.controller.pump(chunk) }
        let finished = await drained(harness.controller, within: limit)
        XCTAssertTrue(finished, "the controller hung on \(label)", file: file, line: line)
        guard finished else { return }

        let ended = states.all.contains {
            if case .detached = $0 { return true }
            if case .closed = $0 { return true }
            return false
        }
        if let ending, ended != ending {
            XCTFail("the session \(ended ? "ended" : "stayed up") on \(label): \(states.all)", file: file, line: line)
        }
        if ended {
            XCTAssertEqual(states.all.last, .detached(.channelAborted), "on \(label)", file: file, line: line)
        }

        VoiceMuxLogger.shared.store.flush()
        let log = VoiceMuxLogger.shared.store.files()
            .map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
        XCTAssertFalse(log.contains(Self.marker), "input reached the log on \(label):\n\(log)", file: file, line: line)
        for logged in log.split(separator: "\n") where logged.contains(" tmux ") {
            XCTAssertLessThan(logged.count, 300, "a long tmux line on \(label): \(logged.prefix(300))",
                              file: file, line: line)
        }
        VoiceMuxLogger.shared.store.clear()
    }

    /// Whether the controller's queue gets to a block within `limit`; a hung parser never does. Polls rather
    /// than awaiting the queue, so a hang fails the test instead of stopping it.
    private func drained(_ controller: TmuxSessionController, within limit: Duration) async -> Bool {
        let reached = Flag()
        controller.queue.async { reached.set() }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: limit)
        while clock.now < deadline {
            if reached.isSet { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return reached.isSet
    }

    private static func fragment(_ random: inout SplitMix64) -> Data {
        let number = Int(random.next() % 1000)
        let pieces: [String] = [
            "%begin \(number) \(number) 1\n",
            "%end \(number) \(number) 1\n",
            "%error \(number) \(number) 1\n",
            "%output %0 hello \(Self.marker)\\015\\012\n",
            "%output %0 \\\(number)\\9\\\n",
            "%output %\(number) x\n",
            "%window-add @\(number)\n",
            "%window-close @\(number)\n",
            "%unlinked-window-close @\(number)\n",
            "%layout-change @0 b7dd,83x44,0,0,0 b7dd,83x44,0,0,0 *\n",
            "%layout-change @0 \(Self.marker)\n",
            "%session-changed $42 main\n",
            "%sessions-changed\n",
            "%pane-mode-changed %0\n",
            "%subscription-changed sub $42 @0 0 %0 : \(Self.marker)\n",
            "%client-detached /dev/ttys001\n",
            "%paste-buffer-changed buffer0\n",
            "%\(Self.marker)\n",
            "\r\n",
            "\n",
        ]
        if random.next() % 6 == 0 {
            let count = Int(random.next() % 64) + 1
            return Data((0..<count).map { _ in UInt8(truncatingIfNeeded: random.next()) })
        }
        return Data(pieces[Int(random.next() % UInt64(pieces.count))].utf8)
    }
}

/// A seedable generator, so a random stream can be replayed from its seed.
private struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }

    func set() { lock.withLock { value = true } }
}

private final class FuzzStateRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [TmuxSessionController.SessionState] = []

    var all: [TmuxSessionController.SessionState] { lock.withLock { states } }

    func append(_ state: TmuxSessionController.SessionState) { lock.withLock { states.append(state) } }
}
