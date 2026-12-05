import XCTest

/// The server's tmux options define the toolbar: its keys and aliases, labelled as tmux labels them, in place of
/// the built-in keys. Tapping an alias sends its keys to the focused pane, or puts its text in the composer.
final class TmuxConfigToolbarUITests: VoiceMuxUITestCase {
    private func launchWithTmuxOptions(_ options: [String: String]) {
        let data = try? JSONSerialization.data(withJSONObject: options, options: [.sortedKeys])
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_OPTIONS"] = data.map { String(decoding: $0, as: UTF8.self) }
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_INPUT_PROBE"] = "1"
        launchSeededSimulatorTerminal()
    }

    private func key(_ index: Int) -> XCUIElement {
        app.buttons["terminal.toolbar-key.\(index)"]
    }

    /// What the simulated tmux server has been sent for its panes, control characters escaped (`\r`).
    private var receivedInput: XCUIElement {
        app.descendants(matching: .any)["simulated-tmux.received-input"].firstMatch
    }

    /// What the simulated server received so far, or empty when it has received nothing.
    private var receivedInputValue: String {
        receivedInput.exists ? (receivedInput.value as? String ?? "") : ""
    }

    private func waitForReceivedInput(_ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(receivedInput.waitForExistence(timeout: 5), "no received-input probe", file: file, line: line)
        let matches = expectation(for: NSPredicate(format: "value == %@", expected), evaluatedWith: receivedInput)
        if XCTWaiter().wait(for: [matches], timeout: 5) != .completed {
            XCTFail(
                "tmux received \(String(describing: receivedInput.value)), not \(expected)",
                file: file, line: line
            )
        }
    }

    private func saveScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testTmuxToolbarReplacesDefaultKeys() {
        launchWithTmuxOptions([
            "@voicemux-toolbar-default": "esc=⎋ @c",
            "@voicemux-alias-c": #"label=hi send="hi{Enter}""#,
        ])

        // The tmux list arrives with the session's first read of its options.
        let hi = key(1)
        XCTAssertTrue(hi.waitForExistence(timeout: 10))
        let labelled = expectation(for: NSPredicate(format: "label == %@", "hi"), evaluatedWith: hi)
        XCTAssertEqual(XCTWaiter().wait(for: [labelled], timeout: 10), .completed, "the toolbar has no hi alias")
        XCTAssertTrue(
            key(2).waitForNonExistence(timeout: 5),
            "the toolbar shows only tmux's two items, not the built-in keys"
        )
        // The relabelled key is still Escape to VoiceOver; it draws tmux's label, ⎋.
        XCTAssertEqual(key(0).label, "Escape")
        saveScreenshot(named: "toolbar-from-tmux")

        hi.tap()
        waitForReceivedInput(#"hi\r"#)
    }

    func testTmuxInsertAliasOpensComposerWithItsText() {
        launchWithTmuxOptions([
            "@voicemux-toolbar-default": "@note",
            "@voicemux-alias-note": #"label=note insert="git commit -m ""#,
        ])

        let note = key(0)
        XCTAssertTrue(note.waitForExistence(timeout: 10))
        let labelled = expectation(for: NSPredicate(format: "label == %@", "note"), evaluatedWith: note)
        XCTAssertEqual(XCTWaiter().wait(for: [labelled], timeout: 10), .completed, "the toolbar has no note alias")

        note.tap()
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the composer didn't open")
        XCTAssertEqual(field.value as? String, "git commit -m ")
    }

    /// With no tmux config the toolbar is the built-in one: Control, Escape and Alt first, by their
    /// names, Control still arming.
    func testNoTmuxConfigKeepsTheBuiltInToolbar() {
        launchWithTmuxOptions([:])
        XCTAssertEqual((0..<3).map { key($0).label }, ["Control", "Escape", "Alt"])
        saveScreenshot(named: "default-toolbar")
        key(0).tap()
        XCTAssertEqual(key(0).value as? String, "Armed")
        key(0).tap()
        XCTAssertNotEqual(key(0).value as? String, "Armed")
    }

    /// The server's collections are tabs in the shortcut palette, after Favorites; an alias there sends as one on
    /// the toolbar does.
    func testPaletteTmuxCollectionRunsItsAlias() {
        launchWithTmuxOptions([
            "@voicemux-alias-x": #"label=hi send="hi{Enter}""#,
            "@voicemux-collection-c": "title=Claude items=@x",
        ])

        let control = key(0)
        XCTAssertTrue(control.waitForExistence(timeout: 10))
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
        let tab = app.buttons["terminal.shortcuts.tab.tmux.c"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "the palette has no tab for tmux's collection")
        tab.tap()

        let alias = app.buttons["terminal.shortcuts.alias.x"]
        XCTAssertTrue(alias.waitForExistence(timeout: 5), "the tmux tab doesn't show its alias")
        XCTAssertEqual(alias.label, "hi")
        saveScreenshot(named: "palette-tmux-collection")

        alias.tap()
        waitForReceivedInput(#"hi\r"#)
        XCTAssertTrue(
            app.buttons["terminal.shortcuts.settings"].waitForNonExistence(timeout: 5),
            "the palette stays open after the alias sent"
        )
    }

    /// Touching and holding an alias in the palette offers what it sends; the detail shows its text as written.
    func testPaletteAliasShowsWhatItSends() {
        launchWithTmuxOptions([
            "@voicemux-alias-x": #"label=hi send="hi{Enter}""#,
            "@voicemux-collection-c": "title=Claude items=@x",
        ])

        let control = key(0)
        XCTAssertTrue(control.waitForExistence(timeout: 10))
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
        let tab = app.buttons["terminal.shortcuts.tab.tmux.c"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
        let alias = app.buttons["terminal.shortcuts.alias.x"]
        XCTAssertTrue(alias.waitForExistence(timeout: 5))
        alias.press(forDuration: 1.2)
        let show = app.buttons["Show What It Sends"]
        XCTAssertTrue(show.waitForExistence(timeout: 5), "no Show What It Sends in the context menu")
        show.tap()

        let text = app.descendants(matching: .any)["tmuxAlias.text"].firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 5), "the alias detail didn't open")
        XCTAssertEqual(text.label, "hi{Enter}")
        saveScreenshot(named: "palette-alias-detail")
        app.buttons["tmuxAlias.done"].tap()
        XCTAssertTrue(text.waitForNonExistence(timeout: 5))
        XCTAssertEqual(receivedInputValue, "", "showing the alias sent nothing")
    }

    /// Duplicate to iPhone on a "From tmux" row in shortcut settings copies the collection and says so, without
    /// opening the row's alias list; tapping the row itself opens it.
    func testDuplicateToIPhoneCopiesWithoutOpeningTheAliasList() {
        launchWithTmuxOptions([
            "@voicemux-alias-x": #"label=hi send="hi{Enter}""#,
            "@voicemux-collection-c": #"title="Tmux Picks" items=@x"#,
        ])

        let control = key(0)
        XCTAssertTrue(control.waitForExistence(timeout: 10))
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["terminal.shortcuts.tab.tmux.c"].waitForExistence(timeout: 10))
        app.buttons["terminal.shortcuts.settings"].tap()

        let duplicate = app.buttons["terminal.shortcuts.tmux.duplicate.c"]
        XCTAssertTrue(duplicate.waitForExistence(timeout: 5), "no Duplicate to iPhone on the tmux row")
        let titles = app.staticTexts.matching(identifier: "Tmux Picks")
        let before = titles.count
        duplicate.tap()

        let note = app.staticTexts["Copied 1 alias to Tmux Picks."]
        XCTAssertTrue(note.waitForExistence(timeout: 5), "no duplicate note")
        XCTAssertEqual(titles.count, before + 1, "no device copy in Collections")
        XCTAssertFalse(app.buttons["tmuxAliases.alias.x"].exists, "the alias list opened")
        XCTAssertTrue(duplicate.isHittable, "shortcut settings stayed on screen")
        saveScreenshot(named: "shortcut-settings-duplicated")

        app.descendants(matching: .any)["terminal.shortcuts.tmux.collection.c"].firstMatch.tap()
        XCTAssertTrue(app.buttons["tmuxAliases.alias.x"].waitForExistence(timeout: 5), "the row didn't open its aliases")
    }

    /// Hiding an alias in shortcut settings' "From tmux" collection takes it out of the palette's tab; the list
    /// keeps it, marked, and Show brings it back.
    func testHidingATmuxAliasTakesItOutOfThePalette() {
        launchWithTmuxOptions([
            "@voicemux-alias-x": #"label=hi send="hi{Enter}""#,
            "@voicemux-alias-y": #"label=bye send="bye{Enter}""#,
            "@voicemux-collection-c": #"title=Claude items="@x @y""#,
        ])

        let control = key(0)
        XCTAssertTrue(control.waitForExistence(timeout: 10))
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
        let tab = app.buttons["terminal.shortcuts.tab.tmux.c"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "the palette has no tab for tmux's collection")
        app.buttons["terminal.shortcuts.settings"].tap()

        let row = app.descendants(matching: .any)["terminal.shortcuts.tmux.collection.c"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let x = app.buttons["tmuxAliases.alias.x"]
        XCTAssertTrue(x.waitForExistence(timeout: 5), "the row didn't open its aliases")
        x.swipeLeft()
        let hide = app.buttons["tmuxAliases.alias.x.hide"]
        XCTAssertTrue(hide.waitForExistence(timeout: 5), "no Hide on the alias")
        XCTAssertEqual(hide.label, "Hide")
        hide.tap()
        XCTAssertTrue(x.images["Hidden"].waitForExistence(timeout: 5), "the hidden alias isn't marked")
        XCTAssertTrue(app.buttons["tmuxAliases.alias.y"].exists, "the other alias stays")
        saveScreenshot(named: "tmux-alias-hidden")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(
            app.staticTexts["1 alias, 1 hidden"].waitForExistence(timeout: 5)
                || row.label.contains("1 alias, 1 hidden"),
            "the collection row doesn't count the hidden alias"
        )
        closeSettingsAndOpenTab(control: control, tab: tab)
        XCTAssertTrue(app.buttons["terminal.shortcuts.alias.y"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["terminal.shortcuts.alias.x"].exists, "the hidden alias is still in the palette")

        app.buttons["terminal.shortcuts.settings"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(x.waitForExistence(timeout: 5))
        x.swipeLeft()
        XCTAssertTrue(hide.waitForExistence(timeout: 5))
        XCTAssertEqual(hide.label, "Show")
        hide.tap()
        XCTAssertTrue(x.images["Hidden"].waitForNonExistence(timeout: 5), "the shown alias is still marked")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        closeSettingsAndOpenTab(control: control, tab: tab)
        XCTAssertTrue(app.buttons["terminal.shortcuts.alias.x"].waitForExistence(timeout: 5), "Show didn't bring it back")
        XCTAssertTrue(app.buttons["terminal.shortcuts.alias.y"].exists)
    }

    /// Closes shortcut settings and opens the palette on the tmux collection's tab.
    private func closeSettingsAndOpenTab(control: XCUIElement, tab: XCUIElement) {
        app.buttons["Close Shortcuts"].tap()
        if !tab.waitForExistence(timeout: 3) {
            control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
        }
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
    }

    /// A key tmux lists twice arms as one: both copies show armed, and either turns it off.
    func testRepeatedModifierArmsBothCopies() {
        launchWithTmuxOptions(["@voicemux-toolbar-default": "ctrl esc ctrl=^"])
        let second = key(2)
        XCTAssertTrue(second.waitForExistence(timeout: 10))
        let labelled = expectation(for: NSPredicate(format: "label == %@", "Control"), evaluatedWith: second)
        XCTAssertEqual(XCTWaiter().wait(for: [labelled], timeout: 10), .completed)

        key(0).tap()
        XCTAssertEqual(key(0).value as? String, "Armed")
        XCTAssertEqual(second.value as? String, "Armed")
        second.tap()
        XCTAssertNotEqual(key(0).value as? String, "Armed")
        XCTAssertNotEqual(second.value as? String, "Armed")
    }

    /// A tmux menu sits on the toolbar as one item; it opens a dropdown of its aliases, and tapping one sends it to
    /// the focused pane as the toolbar's own alias items do.
    func testTmuxMenuOpensAndRunsAnEntry() {
        launchWithTmuxOptions([
            "@voicemux-toolbar-default": "esc @git",
            "@voicemux-menu-git": #"label=git items="@status - @diff""#,
            "@voicemux-alias-status": #"label=status send="git status{Enter}""#,
            "@voicemux-alias-diff": #"label=diff send="git diff{Enter}""#,
        ])

        let git = key(1)
        XCTAssertTrue(git.waitForExistence(timeout: 10))
        let labelled = expectation(for: NSPredicate(format: "label == %@", "git"), evaluatedWith: git)
        XCTAssertEqual(XCTWaiter().wait(for: [labelled], timeout: 10), .completed, "the toolbar has no git menu")

        git.tap()
        let diff = app.buttons["diff"]
        XCTAssertTrue(diff.waitForExistence(timeout: 5), "the menu didn't open")
        XCTAssertTrue(app.buttons["status"].exists)
        saveScreenshot(named: "toolbar-menu-open")

        diff.tap()
        waitForReceivedInput(#"git diff\r"#)
    }

    /// With the software keyboard up, a tmux menu's dropdown draws above the keyboard, not under it: every entry
    /// can be tapped, and tapping one runs it.
    func testTmuxMenuOpensAboveTheKeyboard() {
        launchWithTmuxOptions([
            "@voicemux-toolbar-default": "esc @git",
            "@voicemux-menu-git": #"label=git items="@status - @diff""#,
            "@voicemux-alias-status": #"label=status send="git status{Enter}""#,
            "@voicemux-alias-diff": #"label=diff send="git diff{Enter}""#,
        ])

        let git = key(1)
        XCTAssertTrue(git.waitForExistence(timeout: 10))
        let labelled = expectation(for: NSPredicate(format: "label == %@", "git"), evaluatedWith: git)
        XCTAssertEqual(XCTWaiter().wait(for: [labelled], timeout: 10), .completed, "the toolbar has no git menu")

        let keyboardToggle = app.buttons["terminal.keyboard"]
        XCTAssertTrue(keyboardToggle.waitForExistence(timeout: 5))
        let keyboard = app.keyboards.firstMatch
        if !keyboard.exists { keyboardToggle.tap() }
        XCTAssertTrue(keyboard.waitForExistence(timeout: 8), "the software keyboard didn't come up")
        if app.buttons["Continue"].waitForExistence(timeout: 1) { app.buttons["Continue"].tap() }

        git.tap()
        let diff = app.buttons["diff"]
        XCTAssertTrue(diff.waitForExistence(timeout: 5), "the menu didn't open")
        XCTAssertTrue(keyboard.exists, "opening the menu put the keyboard away")
        let keyboardTop = keyboard.frame.minY
        for entry in [app.buttons["status"], diff] {
            XCTAssertTrue(entry.exists, "\(entry.label) isn't in the menu")
            XCTAssertTrue(entry.isHittable, "\(entry.label) can't be tapped")
            XCTAssertLessThanOrEqual(
                entry.frame.maxY, keyboardTop,
                "\(entry.label) (\(entry.frame)) draws under the keyboard (top \(keyboardTop))"
            )
        }
        saveScreenshot(named: "toolbar-menu-over-keyboard")

        diff.tap()
        waitForReceivedInput(#"git diff\r"#)
    }

    /// A tmux menu's chevron turns up while its dropdown is open, as the history key's does: VoiceOver reads the key
    /// as "Open" then, and as nothing once a pick or a tap outside closes it.
    func testTmuxMenuChevronTurnsUpWhileOpen() {
        launchWithTmuxOptions([
            "@voicemux-toolbar-default": "esc @git",
            "@voicemux-menu-git": #"label=git items="@status - @diff""#,
            "@voicemux-alias-status": #"label=status send="git status{Enter}""#,
            "@voicemux-alias-diff": #"label=diff send="git diff{Enter}""#,
        ])

        let git = key(1)
        XCTAssertTrue(git.waitForExistence(timeout: 10))
        let labelled = expectation(for: NSPredicate(format: "label == %@", "git"), evaluatedWith: git)
        XCTAssertEqual(XCTWaiter().wait(for: [labelled], timeout: 10), .completed, "the toolbar has no git menu")
        XCTAssertEqual(git.value as? String ?? "", "", "the closed menu reads as open")

        git.tap()
        let diff = app.buttons["diff"]
        XCTAssertTrue(diff.waitForExistence(timeout: 5), "the menu didn't open")
        waitForMenuValue(of: git, "Open", "the chevron didn't turn up while the menu is open")
        XCTAssertEqual(
            app.buttons["terminal.toolbar-key.1.entry.2"].label, "diff", "the entry isn't found by its identifier"
        )
        saveScreenshot(named: "toolbar-menu-chevron-open")

        diff.tap()
        waitForReceivedInput(#"git diff\r"#)
        waitForMenuValue(of: git, "", "the chevron didn't turn back after a pick")

        git.tap()
        XCTAssertTrue(diff.waitForExistence(timeout: 5), "the menu didn't open again")
        waitForMenuValue(of: git, "Open", "the chevron didn't turn up the second time")
        app.otherElements["terminal.screen"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
        XCTAssertTrue(diff.waitForNonExistence(timeout: 5), "a tap outside didn't close the menu")
        waitForMenuValue(of: git, "", "the chevron didn't turn back after a tap outside")
    }

    private func waitForMenuValue(
        of key: XCUIElement, _ expected: String, _ message: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        let matches = NSPredicate { _, _ in (key.value as? String ?? "") == expected }
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: matches, object: nil)], timeout: 3)
        XCTAssertEqual(result, .completed, "\(message); value \(String(describing: key.value))", file: file, line: line)
    }
}
