import Foundation

/// Runs a toolbar, composer-row or palette item against a terminal screen, whose input it reaches through the
/// closures it is made with. `GhosttySurfaceScreen.runInputSurfaceItem` makes one for its session.
///
/// Every way a run can fail is logged in the `ui` category as `inputItem.runFailed`, with the item's kind, its
/// key or alias name (or a shortcut's id) and a reason; never an alias's text or anything typed. A send alias or a
/// shortcut that couldn't go out is also a toast, by the name the user tapped.
@MainActor
struct InputSurfaceItemRunner {
    /// Settles the keyboard's draft before an alias or a shortcut, keeping the armed modifiers or not; false when
    /// the draft can't be settled now.
    var finishDraft: (_ preservingModifiers: Bool) -> Bool
    /// Arms or lets go of a modifier; false when it was refused.
    var toggleModifier: (ShortcutModifiers) -> Bool
    /// Sends a non-modifier key as the toolbar does, settling the draft first; false when nothing took it.
    var sendToolbarKey: (GhosttySurfaceKeyEvent) -> Bool
    var clearModifiers: () -> Void
    /// Sends to the session's focused pane.
    var sendText: (_ text: String, _ appliesModifiers: Bool) -> Bool
    var sendKey: (_ event: GhosttySurfaceKeyEvent, _ appliesModifiers: Bool) -> Bool
    var isComposerSubmitting: () -> Bool
    /// Puts text at the composer's caret and opens it.
    var insertIntoComposer: (String) -> Void
    /// After an alias or a shortcut has gone out, or an insert alias has filled the composer: closes the palette.
    var didRun: () -> Void
    /// The pause before a shortcut's auto-submitted Return, as `ShortcutExecutor` takes it.
    var autoSubmitBoundary: () async -> Bool = {
        do {
            try await Task.sleep(for: .milliseconds(75))
            return true
        } catch {
            return false
        }
    }

    var toasts: VoiceMuxToastQueue = .shared

    /// Runs `item`. True means it ran: a key armed its modifier or was sent, an insert alias filled the composer,
    /// or a send alias or a shortcut was accepted and has started sending. False means nothing happened, and the
    /// reason is logged. A send alias or a shortcut that fails part way, after this has returned, is logged too.
    @discardableResult
    func run(_ item: InputSurfaceItem) -> Bool {
        switch item.action {
        case .key(let key): return runKey(key)
        case .alias(let alias): return runAlias(alias)
        case .shortcut(let shortcut): return runShortcut(shortcut)
        case .menu(let menu):
            // A menu opens itself and runs its entries as alias items; it has nothing of its own to run.
            Self.logRunFailure(kind: "menu", name: menu.name, reason: "isMenu")
            return false
        }
    }

    /// A modifier key arms or lets go of its modifier; any other key goes to the terminal.
    @discardableResult
    func runKey(_ key: TerminalToolbarKey) -> Bool {
        // The toolbar shows shell history as its menu; as a key it does nothing.
        if key == .history { return false }
        if let modifier = key.modifier {
            guard toggleModifier(modifier) else {
                Self.logRunFailure(kind: "key", name: key.rawValue, reason: "modifierRefused")
                return false
            }
            return true
        }
        guard let shortcutKey = key.shortcutKey else {
            Self.logRunFailure(kind: "key", name: key.rawValue, reason: "noKeyCode")
            return false
        }
        let event = GhosttySurfaceKeyEvent(
            keyCode: shortcutKey.ghosttyKeyCode, mods: key.shortcutModifiers.ghosttyModifiers
        )
        guard sendToolbarKey(event) else {
            Self.logRunFailure(kind: "key", name: key.rawValue, reason: "keyRefused")
            return false
        }
        return true
    }

    /// A `send` alias goes to the focused pane as its steps say, through `ShortcutExecutor.execute(steps:)`, which
    /// refuses an alias with a step that can't be sent before sending any; the armed modifiers don't apply to it
    /// and are let go. An `insert` alias puts its text at the composer's caret and opens the composer.
    @discardableResult
    func runAlias(_ alias: TmuxAlias) -> Bool {
        switch alias.action {
        case .send(let steps):
            // The alias follows what was typed, so a draft is finished once before it.
            guard finishDraft(false) else {
                Self.logRunFailure(kind: "alias", name: alias.name, reason: "draftRefused")
                return false
            }
            clearModifiers()
            let executor = ShortcutExecutor(
                sendText: { [sendText] in sendText($0, false) },
                sendKey: { [sendKey] in sendKey($0, false) },
                autoSubmitBoundary: autoSubmitBoundary
            )
            let didRun = didRun
            Task { @MainActor in
                let sent = await executor.execute(steps: steps)
                guard sent else {
                    Self.logRunFailure(kind: "alias", name: alias.name, reason: "sendFailed", steps: steps.count)
                    toasts.post(.error, "Couldn’t run “\(alias.label)”")
                    return
                }
                didRun()
            }
            return true
        case .insert(let text):
            guard !isComposerSubmitting() else {
                Self.logRunFailure(kind: "alias", name: alias.name, reason: "composerSubmitting")
                return false
            }
            insertIntoComposer(text)
            didRun()
            return true
        }
    }

    /// A shortcut's sequence follows what was typed, so a draft is finished once before it, keeping the armed
    /// modifiers for the shortcut itself.
    @discardableResult
    func runShortcut(_ shortcut: Shortcut) -> Bool {
        guard finishDraft(true) else {
            Self.logRunFailure(kind: "shortcut", name: shortcut.id.uuidString, reason: "draftRefused")
            return false
        }
        let executor = ShortcutExecutor(
            sendText: { [sendText] in sendText($0, true) },
            sendKey: { [sendKey] in sendKey($0, true) },
            autoSubmitBoundary: autoSubmitBoundary
        )
        let didRun = didRun
        Task { @MainActor in
            guard await executor.execute(shortcut) else {
                Self.logRunFailure(kind: "shortcut", name: shortcut.id.uuidString, reason: "sendFailed")
                toasts.post(.error, "Couldn’t run “\(shortcut.title)”")
                return
            }
            didRun()
        }
        return true
    }

    /// The one place a failed run is logged: a warning, as nothing was lost; the user can try again. The
    /// item's kind and name only, never an alias's text, a shortcut's sequence or anything typed.
    static func logRunFailure(
        kind: String,
        name: String,
        reason: String,
        steps: Int? = nil
    ) {
        if let steps {
            VoiceMuxLog.warning(.ui, "inputItem.runFailed", ["kind": kind, "name": name, "reason": reason, "steps": steps])
        } else {
            VoiceMuxLog.warning(.ui, "inputItem.runFailed", ["kind": kind, "name": name, "reason": reason])
        }
    }
}
