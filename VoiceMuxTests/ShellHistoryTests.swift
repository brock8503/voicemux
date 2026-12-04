@testable import VoiceMux
import XCTest

/// Each shell's history file, read the way the toolbar's history menu shows it: newest first, each command once.
final class ShellHistoryTests: XCTestCase {
    private func fixture(_ shell: ShellHistoryShell) throws -> Data {
        let url = try XCTUnwrap(
            Bundle(for: Self.self).url(forResource: "shell-history-\(shell.rawValue)", withExtension: "txt")
        )
        return try Data(contentsOf: url)
    }

    func testThePanesShellComesFromItsCurrentCommand() {
        XCTAssertEqual(ShellHistoryShell(paneCurrentCommand: "zsh"), .zsh)
        XCTAssertEqual(ShellHistoryShell(paneCurrentCommand: "-bash"), .bash)
        XCTAssertEqual(ShellHistoryShell(paneCurrentCommand: "/usr/local/bin/fish"), .fish)
        XCTAssertNil(ShellHistoryShell(paneCurrentCommand: "vim"))
        XCTAssertNil(ShellHistoryShell(paneCurrentCommand: "sh"))
    }

    /// One a line; bash's `#<seconds>` lines, written with HISTTIMEFORMAT, aren't commands.
    func testBash() throws {
        let commands = ShellHistory.commands(try fixture(.bash), shell: .bash)
        XCTAssertEqual(commands, ["ls -la", "git status", "make test", "git status", "echo \"multi word\""])
        XCTAssertEqual(ShellHistory.recent(commands), ["echo \"multi word\"", "git status", "make test", "ls -la"])
    }

    /// Extended lines lose their time; a command over several lines stays one; zsh's escaped bytes come back
    /// as UTF-8; plain lines read as they are.
    func testZsh() throws {
        let commands = ShellHistory.commands(try fixture(.zsh), shell: .zsh)
        XCTAssertEqual(commands, ["cd ~/src", "for f in *; do\necho $f\ndone", "echo café", "plain command", "cd ~/src"])
        XCTAssertEqual(
            ShellHistory.recent(commands),
            ["cd ~/src", "plain command", "echo café", "for f in *; do\necho $f\ndone"]
        )
    }

    /// `- cmd:` records, with fish's `\n` and `\\`; their `when` and `paths` lines aren't commands.
    func testFish() throws {
        let commands = ShellHistory.commands(try fixture(.fish), shell: .fish)
        XCTAssertEqual(commands, ["ls", "echo a\nb", "printf 'x\\y'", "ls"])
        XCTAssertEqual(ShellHistory.recent(commands), ["ls", "printf 'x\\y'", "echo a\nb"])
    }

    func testTheNewestFiftyByDefault() {
        let commands = (1...80).map { "command \($0)" }
        let recent = ShellHistory.recent(commands)
        XCTAssertEqual(recent.count, ShellHistory.defaultLimit)
        XCTAssertEqual(recent.first, "command 80")
        XCTAssertEqual(recent.last, "command 31")
        XCTAssertEqual(ShellHistory.recent(commands, limit: 3), ["command 80", "command 79", "command 78"])
    }

    /// A read that filled its whole window started mid-file, so its first line may be cut short and goes.
    func testAReadThatFillsItsWindowDropsItsFirstLine() {
        let full = Data(("partial tail of an older command\n" + String(repeating: "x\n", count: 10) + "last\n").utf8)
        XCTAssertEqual(ShellHistory.commands(full, shell: .bash, truncated: true).first, "x")
        XCTAssertEqual(ShellHistory.commands(full, shell: .bash).first, "partial tail of an older command")
    }

    func testAMissingFileIsAnEmptyHistory() {
        let result = VoiceMuxSSHExecResult(exitStatus: 0, stdout: Data(), stderr: Data())
        XCTAssertEqual(ShellHistory(shell: .bash, result: result).entries, [])
    }

    /// Run by `sh` whatever the login shell, reading the end of the shell's own file.
    func testTheRemoteCommandReadsEachShellsFileWithSh() {
        XCTAssertTrue(ShellHistoryShell.bash.remoteCommand.hasPrefix("sh -c '"))
        XCTAssertTrue(ShellHistoryShell.bash.remoteCommand.contains("${HISTFILE:-$HOME/.bash_history}"))
        XCTAssertTrue(ShellHistoryShell.zsh.remoteCommand.contains("${HISTFILE:-${ZDOTDIR:-$HOME}/.zsh_history}"))
        XCTAssertTrue(ShellHistoryShell.fish.remoteCommand.contains("${XDG_DATA_HOME:-$HOME/.local/share}/fish/fish_history"))
        XCTAssertTrue(ShellHistoryShell.fish.remoteCommand.contains("tail -c \(ShellHistory.readBytes)"))
    }

    func testTheMenusHeader() {
        XCTAssertEqual(ShellHistory.header(shell: .bash, serverName: "devbox", limit: 50), "bash · devbox · last 50")
    }

    /// Into the composer when it's open; typed into the pane otherwise, without Enter; a command of several lines
    /// always into the composer, since its newlines would run it.
    func testWhereAPickedCommandGoes() {
        XCTAssertEqual(ShellHistoryInsertion.target(for: "ls", isComposerOpen: true), .composer("ls"))
        XCTAssertEqual(ShellHistoryInsertion.target(for: "ls", isComposerOpen: false), .pane("ls"))
        XCTAssertEqual(ShellHistoryInsertion.target(for: "a\nb", isComposerOpen: false), .composer("a\nb"))
    }
}
