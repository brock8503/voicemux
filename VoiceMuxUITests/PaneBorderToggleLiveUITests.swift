import XCTest

/// Opt-in live test: `pane-border-status` turned on and off while the app is attached, as a config reload does. The
/// border takes a row of each pane's layout cell, so each toggle changes the pane's tmux rows by one; after each, the
/// pane the app shows has as many rows as the shell reports (`tput lines`) and takes keys, in one pane and in a
/// top/bottom split, and again after a switch to the other pane and to another window. See `PaneBorderLiveTestCase`
/// for the session and its cleanup.
final class PaneBorderToggleLiveUITests: PaneBorderLiveTestCase {
    /// Numbers each check's marker, so an earlier check's output still on screen never counts.
    private var checks = 0

    func testBorderToggledInOnePaneKeepsItsRows() throws {
        continueAfterFailure = true
        try startLiveSession()
        typeIntoTerminal("export PS1='$ '; clear")
        assertRowsMatchTheShell(after: "start")
        for value in ["top", "off", "bottom", "off"] {
            typeIntoTerminal("\(tmux) set -w pane-border-status \(value)")
            assertRowsMatchTheShell(after: "border \(value)")
            assertPaneTakesKeys(after: "border \(value)")
        }
    }

    func testBorderToggledInASplitKeepsEachPanesRows() throws {
        continueAfterFailure = true
        try startLiveSession()
        let prompt = "\" export PS1='\\$ '; clear\" Enter"
        typeIntoTerminal("export PS1='$ '; clear")
        typeIntoTerminal(
            "\(tmux) rename-window tw1 \\; split-window -v -d \\; send-keys -t :tw1.2 \(prompt) \\; "
                + "new-window -d -n tw2 \\; split-window -v -d -t :tw2 \\; send-keys -t :tw2.1 \(prompt) \\; "
                + "send-keys -t :tw2.2 \(prompt)"
        )
        assertRowsMatchTheShell(after: "split")
        for value in ["top", "bottom", "off"] {
            typeIntoTerminal(
                "\(tmux) set -w -t :tw1 pane-border-status \(value) \\; set -w -t :tw2 pane-border-status \(value)"
            )
            assertRowsMatchTheShell(after: "border \(value)")
            goToPane("2: ")
            assertRowsMatchTheShell(after: "border \(value), pane 2")
            assertPaneTakesKeys(after: "border \(value), pane 2")
            goToPane("1: ", inWindow: "tw2")
            assertRowsMatchTheShell(after: "border \(value), window tw2")
            assertPaneTakesKeys(after: "border \(value), window tw2")
            goToPane("1: ", inWindow: "tw1")
            assertRowsMatchTheShell(after: "border \(value), back to tw1")
        }
    }

    /// After `step`, the shown pane's grid (the `len` of `terminal.pane.rows`) has the rows the shell reports: a
    /// typed `clear; echo` of `tput lines` shows in the pane, and the grid reaches that many rows within 5 s.
    private func assertRowsMatchTheShell(after step: String, file: StaticString = #filePath, line: UInt = #line) {
        // tmux resizes the pane in its own time after a layout or option change; the shell's rows follow it.
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        checks += 1
        let marker = "VMLINES\(checks)R"
        typeIntoTerminal("clear; echo \(marker)$(tput lines)END")
        let rows = app.descendants(matching: .any)["terminal.pane.rows"].firstMatch
        let deadline = Date().addingTimeInterval(5)
        var shell: Int?
        var grid: Int?
        repeat {
            let value = (rows.exists ? rows.value as? String : nil) ?? ""
            shell = Self.shellRows(in: value, after: marker)
            grid = Self.gridRows(in: value)
            if shell == nil || shell != grid { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        } while (shell == nil || shell != grid) && Date() < deadline
        XCTAssertNotNil(shell, "\(step): the shell's rows never showed in the pane", file: file, line: line)
        if let shell {
            XCTAssertEqual(grid, shell, "\(step): the pane's grid rows differ from the shell's", file: file, line: line)
        }
        hideKeyboard()
    }

    /// The rows the shell printed as `<marker><n>END`.
    private static func shellRows(in value: String, after marker: String) -> Int? {
        guard let start = value.range(of: marker),
              let end = value.range(of: "END", range: start.upperBound..<value.endIndex) else { return nil }
        return Int(value[start.upperBound..<end.lowerBound])
    }

    /// The grid's rows: the `len` of the probe's `offset/maxRow/len` head.
    private static func gridRows(in value: String) -> Int? {
        let head = value.split(separator: " ").first ?? ""
        let parts = head.split(separator: "/")
        return parts.count == 3 ? Int(parts[2]) : nil
    }
}
