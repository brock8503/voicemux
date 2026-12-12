import SwiftUI
import UIKit

extension GhosttySurfaceScreen {
    @ViewBuilder
    func shortcutPaletteLayer() -> some View {
        if isShortcutPalettePresented {
            ZStack(alignment: .bottom) {
                Color.clear
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.easeOut(duration: 0.18)) { isShortcutPalettePresented = false }
                    }

                ShortcutPalette(
                    store: shortcutStore,
                    executeShortcut: executeShortcut,
                    onAddShortcut: addShortcutFromPalette,
                    onEditShortcut: editShortcutFromPalette,
                    onOpenSettings: openShortcutSettingsFromPalette,
                    tmux: presentation.tmuxConfig,
                    runAlias: { runAlias($0) },
                    showAliasDetail: showAliasDetailFromPalette,
                    shellHistory: shellHistory.map { source in
                        (source, { pickShellHistoryCommand($0, source: source) })
                    }
                )
                .padding(.horizontal, 18)
                .padding(.bottom, 8)
            }
            // Grows out of the bottom leading corner, where the first key sits, as an iOS menu grows out of the
            // button touched.
            .transition(.scale(scale: 0.6, anchor: .bottomLeading).combined(with: .opacity))
        }
    }

    /// The palette's Add: a new shortcut in the default collection, kept as a favorite, or Settings without one.
    private func addShortcutFromPalette() {
        isShortcutPalettePresented = false
        guard let defaultCollection = shortcutStore.snapshot.defaultShortcutCollectionID else {
            presentAfterDockingAgent { isShortcutsSettingsPresented = true }
            return
        }
        presentAfterDockingAgent {
            shortcutEditorRequest = .new(
                defaultCollection: defaultCollection,
                favoriteOnSave: true,
                snapshot: shortcutStore.snapshot
            )
        }
    }

    private func editShortcutFromPalette(_ shortcut: Shortcut) {
        isShortcutPalettePresented = false
        presentAfterDockingAgent {
            shortcutEditorRequest = .edit(shortcut, snapshot: shortcutStore.snapshot)
        }
    }

    private func openShortcutSettingsFromPalette() {
        isShortcutPalettePresented = false
        presentAfterDockingAgent { isShortcutsSettingsPresented = true }
    }

    private func showAliasDetailFromPalette(_ alias: TmuxAlias) {
        isShortcutPalettePresented = false
        presentAfterDockingAgent { aliasDetailRequest = TmuxAliasDetailRequest(alias: alias) }
    }

    func showShortcutPalette() {
        terminalInputController.clearModifiers()
        withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) { isShortcutPalettePresented = true }
    }

    /// Runs a toolbar, composer-row or palette item: the one path for every caller that runs an
    /// `InputSurfaceItem`, the toolbar's taps among them. The shortcut palette's tmux collections should call this
    /// too (or `runAlias` for a bare alias), rather than running aliases themselves.
    /// - A key arms its modifier (Control, Shift, Alt), or goes to the terminal as a toolbar key does, settling
    ///   the keyboard's draft first.
    /// - A `send` alias goes to this session's focused pane through `ShortcutExecutor.execute(steps:)`, without
    ///   the armed modifiers; an `insert` alias puts its text at the composer's caret and opens it.
    /// - A shortcut runs as the palette's do.
    ///
    /// Returns true when the item ran: a key armed or was sent, an insert alias filled the composer, or a send
    /// alias or a shortcut was accepted and has started sending (it sends after this returns). False means nothing
    /// happened. Every failure, including a send that fails after this returns, is logged by
    /// `InputSurfaceItemRunner` as `inputItem.runFailed`.
    @discardableResult
    func runInputSurfaceItem(_ item: InputSurfaceItem) -> Bool {
        itemRunner.run(item)
    }

    /// Runs one of the session's server's tmux aliases, as `runInputSurfaceItem` runs an alias item.
    @discardableResult
    func runAlias(_ alias: TmuxAlias) -> Bool {
        itemRunner.runAlias(alias)
    }

    /// Runs this screen's items against its terminal and composer.
    private var itemRunner: InputSurfaceItemRunner {
        InputSurfaceItemRunner(
            finishDraft: { preservingModifiers in
                keyboardResponderHandoff.resolveTerminalComposition(
                    for: .finish(preservingModifiers: preservingModifiers)
                ) != .refused
            },
            toggleModifier: toggleModifier,
            sendToolbarKey: performToolbarKey,
            clearModifiers: { terminalInputController.clearModifiers() },
            sendText: { sendTerminalText($0, appliesModifiers: $1) },
            sendKey: { sendTerminalKeyEvent($0, appliesModifiers: $1) },
            isComposerSubmitting: { composer.isSubmitting },
            insertIntoComposer: { text in
                withAnimation(GhosttyKeyboardChromeAnimation.composerTransition) {
                    composer.insert(text)
                }
            },
            didRun: { isShortcutPalettePresented = false }
        )
    }

    /// Runs a shortcut from the palette; a failure is logged by the runner.
    private func executeShortcut(_ shortcut: Shortcut) {
        itemRunner.runShortcut(shortcut)
    }

    /// Arms or lets go of `modifier`; false when arming was refused, as a draft that can't be finished refuses it.
    @discardableResult
    private func toggleModifier(_ modifier: ShortcutModifiers) -> Bool {
        // A modifier arms for what comes next, so a draft typed before it is finished first.
        let arms = !terminalInputController.armedModifiers.contains(modifier)
        if arms,
           keyboardResponderHandoff.resolveTerminalComposition(
               for: .finish(preservingModifiers: true)
           ) == .refused {
            return false
        }
        terminalInputController.toggleModifier(modifier)
        // Control and Alt usually go with a letter, so they bring up the keyboard. Shift doesn't: the
        // keyboard has its own Shift for letters, so a toolbar Shift is for a toolbar key or Return.
        if arms, modifier != .shift, inputCoordinator.keyboardMode == .hidden {
            showSystemKeyboard()
        }
        return true
    }

    /// A toolbar key settles the keyboard's draft first: Return confirms it and Escape cancels it,
    /// either without reaching the terminal; Backspace and Delete do nothing while it is open; any
    /// other key finishes it, keeping the armed modifiers for the key itself. Without a draft the key goes
    /// to the terminal.
    private func performToolbarKey(_ event: GhosttySurfaceKeyEvent) -> Bool {
        let (action, consumesDraft): (GhosttyTerminalCompositionAction, Bool) = switch event.keyCode {
        case .enter: (.finish(preservingModifiers: false), true)
        case .escape: (.cancel, true)
        case .backspace, .delete: (.delete, true)
        default: (.finish(preservingModifiers: true), false)
        }
        switch keyboardResponderHandoff.resolveTerminalComposition(for: action) {
        case .refused:
            return false
        case .noDraft:
            return sendTerminalKeyEvent(event)
        case .canceled:
            // The modifiers were armed for the draft that is gone, not for whatever comes next.
            terminalInputController.clearModifiers()
        case .finished, .kept:
            break
        }
        return consumesDraft || sendTerminalKeyEvent(event)
    }
}
