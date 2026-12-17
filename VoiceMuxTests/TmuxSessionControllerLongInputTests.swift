import Foundation
import XCTest

@testable import VoiceMux

/// Long input reaches tmux whole and in order. tmux 3.8's command parser fails a send-keys with about 10,000 keys
/// ("parse error: yacc stack overflow") and drops all of it, so the controller sends long input in several.
@MainActor
final class TmuxSessionControllerLongInputTests: TmuxControllerTestCase {
    /// About 30 KB, with multi-byte characters, so a split could fall inside one.
    private static let longText = Data(
        (0 ..< 1_500).map { "line \($0) é ✓ 🙂\r" }.joined().utf8
    )

    func testLongInputArrivesWholeAndInOrderInSendsTmuxParses() async throws {
        let harness = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        XCTAssertGreaterThan(Self.longText.count, 20_000)

        XCTAssertTrue(harness.controller.sendInput(paneID: 0, Self.longText))
        let sends = try await sendKeys(from: harness)

        XCTAssertGreaterThan(sends.count, 1, "the input went as one send-keys tmux can't parse")
        XCTAssertEqual(sends.reduce(Data(), +), Self.longText, "the input arrived changed or out of order")
    }

    func testLongTrackedInputCompletesOnceEverySendIsAnswered() async throws {
        let harness = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        let results = LongInputResults()
        let completed = expectation(description: "tracked input completed")
        XCTAssertTrue(harness.controller.sendTrackedInput(paneID: 0, Self.longText) { result in
            results.append(result)
            completed.fulfill()
        })
        let sends = try await sendKeys(from: harness)
        XCTAssertGreaterThan(sends.count, 1, "the input went as one send-keys tmux can't parse")
        XCTAssertEqual(sends.reduce(Data(), +), Self.longText)

        var commandNumber = harness.nextCommandNumber
        harness.controller.pump(Data(responseBlocks(count: sends.count - 1, commandNumber: &commandNumber).utf8))
        await drain(harness.controller)
        XCTAssertEqual(results.values, [], "it completed before tmux answered every send")

        harness.controller.pump(Data(responseBlock(commandNumber: &commandNumber).utf8))
        await fulfillment(of: [completed], timeout: 1)
        XCTAssertEqual(results.values, [true])
    }

    func testLongTrackedInputFailsWhenTmuxRefusesOneSend() async throws {
        let harness = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        let results = LongInputResults()
        let completed = expectation(description: "tracked input completed")
        XCTAssertTrue(harness.controller.sendTrackedInput(paneID: 0, Self.longText) { result in
            results.append(result)
            completed.fulfill()
        })
        let sends = try await sendKeys(from: harness)
        XCTAssertGreaterThan(sends.count, 1)

        var commandNumber = harness.nextCommandNumber
        harness.controller.pump(Data(errorBlock(commandNumber: &commandNumber, body: "refused").utf8))
        harness.controller.pump(Data(responseBlocks(count: sends.count - 1, commandNumber: &commandNumber).utf8))
        await fulfillment(of: [completed], timeout: 1)
        XCTAssertEqual(results.values, [false])
    }

    func testShortInputStillGoesAsOneSend() async throws {
        let harness = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        XCTAssertTrue(harness.controller.sendInput(paneID: 0, Data("ls\r".utf8)))
        let sends = try await sendKeys(from: harness)
        XCTAssertEqual(sends, [Data("ls\r".utf8)])
    }

    /// The bytes of each send-keys the controller wrote, in order, each one checked to be short enough for tmux.
    func testNoSendEndsInsideAnEscapeSequence() {
        let size = TmuxSendKeysChunks.maxBytes
        let end = Data("\u{1B}[201~".utf8)
        for cut in 1 ..< end.count {
            // The paste's end marker straddles the first send's limit, `cut` bytes of it before.
            let bytes = Data(repeating: 0x61, count: size - cut) + end + Data(repeating: 0x62, count: 100)
            let chunks = TmuxSendKeysChunks.split(bytes)
            XCTAssertEqual(chunks.reduce(Data(), +), bytes)
            XCTAssertEqual(chunks.first?.count, size - cut, "cut \(cut): the first send ends inside ESC[201~")
            XCTAssertTrue(chunks.allSatisfy { $0.count <= size })
        }
        // Escapes all the way still split, each piece short of the next ESC and none empty.
        let escapes = Data(repeating: 0x1B, count: size * 3)
        let pieces = TmuxSendKeysChunks.split(escapes)
        XCTAssertEqual(pieces.reduce(Data(), +), escapes)
        XCTAssertTrue(pieces.allSatisfy { !$0.isEmpty && $0.count <= size })
    }

    private func sendKeys(from harness: ReadyControllerHarness) async throws -> [Data] {
        await drain(harness.controller)
        let commands = harness.recorder.takeStrings().joined().split(separator: "\n").map(String.init)
        return try commands.map { command in
            let keys = command.split(separator: " ").count - 4
            XCTAssertLessThanOrEqual(keys, 8_000, "a send-keys of \(keys) keys overflows tmux's parser")
            return try XCTUnwrap(SimulatedTmuxServer.sentInput(in: command), command)
        }
    }
}

private final class LongInputResults: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Bool] = []

    func append(_ value: Bool) {
        lock.withLock { stored.append(value) }
    }

    var values: [Bool] {
        lock.withLock { stored }
    }
}
