import XCTest
@testable import VoiceMux

/// Running a toolbar or palette item says whether it ran, and every way it can fail is in the log with the item's
/// kind and name, never an alias's text.
@MainActor
final class InputSurfaceItemRunnerTests: XCTestCase {
    private final class Terminal {
        var draftSettles = true
        var modifierTakes = true
        var keyTakes = true
        var textTakes = true
        var isSubmitting = false
        var sent: [String] = []
        var keys: [GhosttySurfaceKeyEvent] = []
        var inserted: [String] = []
        var toggled: [ShortcutModifiers] = []
        var ran = 0
    }

    private func runner(_ terminal: Terminal) -> InputSurfaceItemRunner {
        InputSurfaceItemRunner(
            finishDraft: { _ in terminal.draftSettles },
            toggleModifier: { modifier in
                guard terminal.modifierTakes else { return false }
                terminal.toggled.append(modifier)
                return true
            },
            sendToolbarKey: { event in
                guard terminal.keyTakes else { return false }
                terminal.keys.append(event)
                return true
            },
            clearModifiers: {},
            sendText: { text, _ in
                guard terminal.textTakes else { return false }
                terminal.sent.append(text)
                return true
            },
            sendKey: { event, _ in
                terminal.keys.append(event)
                return true
            },
            isComposerSubmitting: { terminal.isSubmitting },
            insertIntoComposer: { terminal.inserted.append($0) },
            didRun: { terminal.ran += 1 },
            autoSubmitBoundary: { true }
        )
    }

    private let secret = "s3cret-alias-text"

    private func alias(_ name: String, _ action: TmuxAliasAction) -> InputSurfaceItem {
        let alias = TmuxAlias(name: name, label: name, symbol: nil, hint: nil, action: action, sourceText: secret)
        return InputSurfaceItem(id: "alias.\(name).0", label: name, symbol: nil, origin: .tmux, action: .alias(alias))
    }

    private func key(_ key: TerminalToolbarKey) -> InputSurfaceItem {
        InputSurfaceItem(id: "key.\(key.rawValue).0", label: key.toolbarTitle, symbol: nil, origin: .builtIn, action: .key(key))
    }

    private func shortcut() -> Shortcut {
        Shortcut(
            collection: ShortcutCollectionID(rawValue: "mine"), title: "Review",
            sequence: .text(secret, submit: false), sortIndex: 0
        )
    }

    /// The app's log as written so far, its last lines.
    private func logTail() -> String {
        VoiceMuxLog.flush()
        return VoiceMuxLogger.shared.store.files()
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            .joined()
            .split(separator: "\n")
            .suffix(50)
            .joined(separator: "\n")
    }

    private func waitForLog(_ fragment: String, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<200 where !logTail().contains(fragment) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(logTail().contains(fragment), logTail(), file: file, line: line)
    }

    func testRunsAndSaysSo() async {
        let terminal = Terminal()
        let runner = runner(terminal)
        XCTAssertTrue(runner.run(key(.control)))
        XCTAssertEqual(terminal.toggled, [.control])
        XCTAssertTrue(runner.run(key(.escape)))
        XCTAssertEqual(terminal.keys.count, 1)
        XCTAssertTrue(runner.run(alias("note", .insert("ls -la"))))
        XCTAssertEqual(terminal.inserted, ["ls -la"])
        XCTAssertTrue(runner.run(alias("hi", .send([.text("hi")]))))
        for _ in 0..<200 where terminal.sent.isEmpty { await Task.yield() }
        XCTAssertEqual(terminal.sent, ["hi"])
        XCTAssertTrue(runner.runShortcut(shortcut()))
        for _ in 0..<200 where terminal.sent.count < 2 { await Task.yield() }
        XCTAssertEqual(terminal.sent.count, 2)
        for _ in 0..<200 where terminal.ran < 3 { await Task.yield() }
        XCTAssertEqual(terminal.ran, 3, "the insert, the send and the shortcut each close the palette")
    }

    func testARefusedSendAliasReturnsFalseAndLogs() {
        let terminal = Terminal()
        terminal.draftSettles = false
        XCTAssertFalse(runner(terminal).run(alias("refusedsend", .send([.text("x")]))))
        XCTAssertEqual(terminal.sent, [])
        let log = logTail()
        XCTAssertTrue(
            log.contains("warning ui inputItem.runFailed kind=alias name=refusedsend reason=draftRefused"), log
        )
        XCTAssertFalse(log.contains(secret), log)
    }

    func testASendThatFailsAfterStartingIsLogged() async {
        let terminal = Terminal()
        terminal.textTakes = false
        XCTAssertTrue(runner(terminal).run(alias("failedsend", .send([.text("x"), .text("y")]))), "it started")
        await waitForLog("warning ui inputItem.runFailed kind=alias name=failedsend reason=sendFailed steps=2")
        XCTAssertEqual(terminal.ran, 0, "the palette stays up")
        XCTAssertFalse(logTail().contains(secret))
    }

    func testAnInsertWhileTheComposerSendsReturnsFalseAndLogs() {
        let terminal = Terminal()
        terminal.isSubmitting = true
        XCTAssertFalse(runner(terminal).run(alias("busyinsert", .insert(secret))))
        XCTAssertEqual(terminal.inserted, [])
        let log = logTail()
        XCTAssertTrue(
            log.contains("warning ui inputItem.runFailed kind=alias name=busyinsert reason=composerSubmitting"), log
        )
        XCTAssertFalse(log.contains(secret), log)
    }

    func testARefusedKeyReturnsFalseAndLogs() {
        let terminal = Terminal()
        terminal.keyTakes = false
        terminal.modifierTakes = false
        XCTAssertFalse(runner(terminal).run(key(.pageUp)))
        XCTAssertFalse(runner(terminal).run(key(.alt)))
        let log = logTail()
        XCTAssertTrue(log.contains("warning ui inputItem.runFailed kind=key name=pageUp reason=keyRefused"), log)
        XCTAssertTrue(log.contains("warning ui inputItem.runFailed kind=key name=alt reason=modifierRefused"), log)
    }

    func testARefusedShortcutReturnsFalseAndLogs() {
        let terminal = Terminal()
        terminal.draftSettles = false
        let shortcut = shortcut()
        XCTAssertFalse(runner(terminal).runShortcut(shortcut))
        let log = logTail()
        XCTAssertTrue(
            log.contains("warning ui inputItem.runFailed kind=shortcut name=\(shortcut.id.uuidString) reason=draftRefused"),
            log
        )
        XCTAssertFalse(log.contains(secret), log)
    }

    /// A menu opens itself; it is not something to run, so running one does nothing and says why.
    func testAMenuDoesNotRunAndLogs() {
        let terminal = Terminal()
        let menu = TmuxMenu(name: "gitmenu", label: "git", symbol: nil, entries: [])
        let item = InputSurfaceItem(id: "menu.gitmenu.0", label: "git", symbol: nil, origin: .tmux, action: .menu(menu))
        XCTAssertFalse(runner(terminal).run(item))
        XCTAssertEqual(terminal.ran, 0)
        let log = logTail()
        XCTAssertTrue(log.contains("warning ui inputItem.runFailed kind=menu name=gitmenu reason=isMenu"), log)
    }
}
