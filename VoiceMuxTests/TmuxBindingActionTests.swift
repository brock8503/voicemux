import XCTest
@testable import VoiceMux

final class TmuxBindingActionTests: XCTestCase {
    private func action(_ commands: String...) -> TmuxBindingAction {
        TmuxBindingAction.plan(TmuxKeyBinding(key: TmuxKey(modifiers: [], base: "x"), repeats: false, commands: commands))
    }

    func testPlainCommandsRunOverTheControlChannel() {
        XCTAssertEqual(action("split-window -h"), .run(["split-window -h"]))
        XCTAssertEqual(action("new-window"), .run(["new-window"]))
        XCTAssertEqual(action("select-pane -L"), .run(["select-pane -L"]))
        XCTAssertEqual(action("splitw -v -c \"#{pane_current_path}\""), .run(["splitw -v -c \"#{pane_current_path}\""]))
        XCTAssertEqual(action("next-window", "select-pane -t :.+"), .run(["next-window", "select-pane -t :.+"]))
    }

    func testSendPrefixSendsTheFirstOrSecondPrefix() {
        XCTAssertEqual(action("send-prefix"), .sendPrefix(secondary: false))
        XCTAssertEqual(action("send-prefix -2"), .sendPrefix(secondary: true))
    }

    func testCommandsWithAnAppUIOpenIt() {
        XCTAssertEqual(action("copy-mode"), .copyMode)
        XCTAssertEqual(action("resize-pane -Z"), .toggleZoom)
        XCTAssertEqual(action("choose-tree -Zs"), .showSessions)
        XCTAssertEqual(action("choose-session"), .showSessions)
        XCTAssertEqual(action("choose-tree -Zw"), .showWindows)
        XCTAssertEqual(action("choose-window"), .showWindows)
        XCTAssertEqual(action("confirm-before -p \"kill-pane #P? (y/n)\" kill-pane"), .confirmClosePane)
        XCTAssertEqual(action("confirm-before -p \"kill-window #W? (y/n)\" kill-window"), .confirmCloseWindow)
    }

    func testWhatThePolicyRefusesIsRefused() {
        guard case .refuse = action("kill-server") else { return XCTFail("kill-server ran") }
        guard case .refuse = action("resize-pane -x 10") else { return XCTFail("resize-pane -x ran") }
        guard case .refuse = action("source-file ~/.tmux.conf") else { return XCTFail("source-file ran") }
        guard case .refuse = action("switch-client -n") else { return XCTFail("switch-client ran") }
    }

    /// Detaching goes back to the app's Home, as its own Home button does: the session stays on the server and
    /// detach-client is never sent.
    func testDetachGoesHome() {
        XCTAssertEqual(action("detach-client"), .goHome)
        XCTAssertEqual(action("detach"), .goHome)
        XCTAssertEqual(action("detach-client -P"), .goHome)
        guard case .refuse = action("detach-client", "new-window") else { return XCTFail("detach-client ran") }
    }

    func testAResizeInOneDirectionRunsAtTheFocusedPane() {
        XCTAssertEqual(action("resize-pane -L 5"), .run(["resize-pane -L 5"]))
        XCTAssertEqual(action("resize-pane -U"), .run(["resize-pane -U"]))
        XCTAssertEqual(TmuxBindingAction.targeted(["resize-pane -L 5"], at: TmuxPaneID(rawValue: 7)),
                       ["resize-pane -t %7 -L 5"])
        XCTAssertEqual(TmuxEscapeHatchPolicy.check("resize-pane -t %7 -L 5"), .allowed)
    }

    func testOneRefusedCommandRefusesTheWholeList() {
        guard case .refuse = action("source-file /home/me/.tmux.conf", "display-message \"Reloaded\"") else {
            return XCTFail("half the list ran")
        }
    }

    func testPromptsMenusAndPopupsAreRefused() {
        for command in ["command-prompt", "command-prompt -I \"#W\" \"rename-window -- '%%'\"", "display-menu -T x",
                        "display-popup", "confirm-before kill-session", "choose-buffer -Z", "choose-client -Z",
                        "display-panes", "customize-mode -Z", "suspend-client", "lock-client"] {
            guard case .refuse = action(command) else { return XCTFail("\(command) ran") }
        }
    }

    func testShellCommandsAreNeverRunFromAKey() {
        for command in ["run-shell 'make'", "if-shell -b 'true' 'new-window'", "pipe-pane -o 'cat >>~/log'",
                        "split-window -h htop", "new-window -n top 'top'", "respawn-pane -k 'vim'",
                        "send-keys -X copy-pipe-and-cancel pbcopy"] {
            guard case .refuse = action(command) else { return XCTFail("\(command) ran") }
        }
        XCTAssertEqual(action("split-window -h -c '#{pane_current_path}'"), .run(["split-window -h -c '#{pane_current_path}'"]))
        XCTAssertEqual(action("new-window -n logs"), .run(["new-window -n logs"]))
    }

    func testTheFirstPaneCommandIsTargetedAtTheFocusedPane() {
        let pane = TmuxPaneID(rawValue: 7)
        XCTAssertEqual(TmuxBindingAction.targeted(["split-window -h"], at: pane), ["split-window -t %7 -h"])
        XCTAssertEqual(TmuxBindingAction.targeted(["select-pane -L"], at: pane), ["select-pane -t %7 -L"])
        XCTAssertEqual(TmuxBindingAction.targeted(["kill-pane"], at: pane), ["kill-pane -t %7"])
        XCTAssertEqual(TmuxBindingAction.targeted(["select-pane -t :.+"], at: pane), ["select-pane -t :.+"])
        XCTAssertEqual(TmuxBindingAction.targeted(["new-window"], at: pane), ["new-window"])
        XCTAssertEqual(
            TmuxBindingAction.targeted(["split-window", "select-pane -L"], at: pane),
            ["split-window -t %7", "select-pane -L"]
        )
        XCTAssertEqual(TmuxBindingAction.targeted(["splitw -h"], at: nil), ["splitw -h"])
    }
}
