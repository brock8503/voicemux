import Foundation
import XCTest

@testable import Remux

@MainActor
final class TmuxSessionControllerCommandRunnerTests: TmuxControllerTestCase {
    func testRunWritesCommandAndReturnsBody() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        var n = h.nextCommandNumber
        let reply = Task { try await h.controller.run("list-sessions -F '#{session_name}'") }
        try await waitUntil("not written") { h.recorder.hasWrites }
        XCTAssertEqual(h.recorder.takeStrings(), ["list-sessions -F '#{session_name}'\n"])
        h.controller.pump(Data(responseBlock(commandNumber: &n, body: "init\nlogs\n").utf8))
        let body = try await reply.value
        XCTAssertEqual(body, "init\nlogs")
    }

    func testRunRejectsNewlines() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        await XCTAssertThrowsErrorAsync(try await h.controller.run("ls\nkill-server")) {
            XCTAssertEqual($0 as? TmuxCommandError, .invalidCommand)
        }
        await XCTAssertThrowsErrorAsync(try await h.controller.run("ls\rkill-server")) {
            XCTAssertEqual($0 as? TmuxCommandError, .invalidCommand)
        }
        await drain(h.controller)
        XCTAssertFalse(h.recorder.hasWrites)
    }

    func testRunSurfacesTmuxErrorBody() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        var n = h.nextCommandNumber
        let reply = Task { try await h.controller.run("kill-session -t x") }
        try await waitUntil("not written") { h.recorder.hasWrites }
        _ = h.recorder.takeStrings()
        h.controller.pump(Data(errorBlock(commandNumber: &n, body: "can't find session: x").utf8))
        await XCTAssertThrowsErrorAsync(try await reply.value) {
            XCTAssertEqual($0 as? TmuxCommandError, .commandFailed("can't find session: x"))
        }
    }

    func testRunPassesQuotedArgumentsVerbatim() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        var n = h.nextCommandNumber
        let command = "send-keys -t %1 'echo \"$HOME\"' Enter"
        let reply = Task { try await h.controller.run(command) }
        try await waitUntil("not written") { h.recorder.hasWrites }
        XCTAssertEqual(h.recorder.takeStrings(), [command + "\n"])
        h.controller.pump(Data(responseBlock(commandNumber: &n).utf8))
        let body = try await reply.value
        XCTAssertEqual(body, "")
    }

    func testConcurrentRunsResolveToTheirOwnReplies() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        var n = h.nextCommandNumber
        let first = Task { try await h.controller.run("display-message -p first") }
        try await waitUntil("first not written") { h.recorder.hasWrites }
        XCTAssertEqual(h.recorder.takeStrings(), ["display-message -p first\n"])
        let second = Task { try await h.controller.run("display-message -p second") }
        try await waitUntil("second not written") { h.recorder.hasWrites }
        XCTAssertEqual(h.recorder.takeStrings(), ["display-message -p second\n"])

        h.controller.pump(Data(
            (responseBlock(commandNumber: &n, body: "one\n")
                + responseBlock(commandNumber: &n, body: "two\n")).utf8
        ))
        let firstBody = try await first.value
        let secondBody = try await second.value
        XCTAssertEqual(firstBody, "one")
        XCTAssertEqual(secondBody, "two")
    }

    func testRunFailsOutstandingCommandsOnShutdown() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        let reply = Task { try await h.controller.run("list-sessions") }
        try await waitUntil("not written") { h.recorder.hasWrites }
        _ = h.recorder.takeStrings()

        await shutDown(h.controller)

        await XCTAssertThrowsErrorAsync(try await reply.value) {
            XCTAssertEqual($0 as? TmuxCommandError, .sessionUnavailable)
        }
    }

    func testRunAfterShutdownFailsWithoutWriting() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        await shutDown(h.controller)
        await XCTAssertThrowsErrorAsync(try await h.controller.run("list-sessions")) {
            XCTAssertEqual($0 as? TmuxCommandError, .sessionUnavailable)
        }
        XCTAssertFalse(h.recorder.hasWrites)
    }
}

@MainActor
private func XCTAssertThrowsErrorAsync<T>(
    _ expression: @autoclosure () async throws -> T,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ verify: (Error) -> Void
) async {
    do {
        _ = try await expression()
        XCTFail("expected error", file: file, line: line)
    } catch {
        verify(error)
    }
}
