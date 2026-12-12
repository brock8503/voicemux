import Combine
import SwiftUI
import UIKit

extension GhosttySurfaceScreen {
    /// None while an attachment or picture drawer is up. A tap behind one at half height reaches the terminal, but
    /// the preview sheet can't show over the drawer: SwiftUI held it and showed it on its own once the drawer closed.
    var previewSelectionUnlessADrawerIsUp: ((UUID, TerminalPreviewCandidate) -> Void)? {
        guard attachmentPreviewRequest == nil, terminalImagePreview.image == nil else { return nil }
        return onPreviewSelection
    }

    var terminalImagePreviewBinding: Binding<GhosttyTerminalImage?> {
        Binding(
            get: { terminalImagePreview.image },
            set: { image in
                if image == nil {
                    terminalImagePreview.close()
                }
            }
        )
    }

    /// The terminal's toolbar: its foot (`.bottom`) or its head (`.top`).
    func keyboardChrome(_ section: GhosttyKeyboardChromeSection, isCompact: Bool) -> some View {
        let renderedKeyboardMode = inputCoordinator.keyboardMode
        let screenProjection = model.terminalScreenPresentationProjection
        let interactionProjection = screenProjection.interaction
        return GhosttyKeyboardChrome(
            section: section,
            keyboardMode: renderedKeyboardMode,
            isEnabled: isTerminalInputAvailable,
            isInteractionLocked: composer.isSubmitting,
            isCompact: isCompact,
            armedModifiers: terminalInputController.armedModifiers,
            toolbarItems: shownItems(presentation.toolbarItems),
            toolbarKeyPage: $toolbarKeyPage,
            isOnScreen: isSelected && !isTerminalCovered,
            topLevelNoun: model.topLevelNoun,
            selectedWindowIndex: interactionProjection.selectedWindowIndex,
            windowCount: interactionProjection.windowCount,
            paneCount: interactionProjection.paneCount,
            isComposerPresented: isActiveComposerPresented,
            location: navigationLocation,
            openTitlePart: isNavigationMenuPresented ? navigationMenuSource : nil,
            onShowNavigation: { openNavigationMenu(from: .menu) },
            onShowWindows: { openNavigationMenu(from: .window) },
            onShowPanes: navigationLocationPanesAction,
            onShowSessions: { openNavigationMenu(from: .session) },
            onOpenComposer: openComposer,
            onToggleKeyboard: toggleKeyboardChrome,
            onShowShortcuts: showShortcutPalette,
            onRunItem: runInputSurfaceItem,
            composerContent: { selectedComposerBar() },
            shellHistory: shellHistory.map { source in (source, { pickShellHistoryCommand($0, source: source) }) }
        )
    }

    /// The toolbar's or composer row's items with the history key only when the focused pane has commands to list.
    func shownItems(_ items: [InputSurfaceItem]) -> [InputSurfaceItem] {
        _ = shellHistoryRevision
        guard let shellHistory else { return items }
        return shellHistory.cache.shownItems(items, pane: shellHistory.focusedPane())
    }

    /// The pane whose history is kept read: the focused one, while this session is shown and the toolbar or composer
    /// row lists the key.
    var followedShellHistoryPane: TmuxPaneID? {
        guard let shellHistory else { return nil }
        return ShellHistoryCache.followedPane(
            isSelected: isSelected,
            items: presentation.toolbarItems + presentation.composerItems,
            focusedPane: shellHistory.focusedPane()
        )
    }

    /// Puts a command picked from the shell history menu at the prompt, or in the composer when it's open, without
    /// Enter, as an alias would; the pane's history is read again, since the command will likely run.
    func pickShellHistoryCommand(_ command: String, source: ShellHistorySource) {
        let action: TmuxAliasAction = switch ShellHistoryInsertion.target(
            for: command, isComposerOpen: isActiveComposerPresented
        ) {
        case .composer(let text): .insert(text)
        case .pane(let text): .send([.text(text)])
        }
        runAlias(TmuxAlias(name: "shell-history", label: "History", symbol: nil, hint: nil, action: action, sourceText: ""))
        if let pane = source.focusedPane() { source.cache.refresh(pane) }
    }

    /// Whether a sheet, drawer or panel is over the terminal's bottom chrome (the agent's dock, the toolbar keys
    /// and the compose bar), which then hides: the agent's drawer or voice screen, the app's sheets, the Tabs
    /// and Panes sheets, the shortcut palette, its settings and editor, and the attachment preview and camera.
    /// Only the agent's drawer and voice screen leave the top chrome showing (`isTopChromeCovered`).
    var isBottomChromeCovered: Bool {
        isAgentDrawerPresented || isTopChromeCovered
    }

    /// Whether a sheet or panel is over the terminal's top chrome (the location title and the navigation
    /// button), which then hides: everything that covers the bottom chrome but the agent's drawer, whose medium
    /// detent leaves the top of the terminal in view, and the voice screen, which covers it all anyway.
    /// The top row's opacity: none while covered, and while the agent's voice screen shows its own copy, fading
    /// in only once that copy has faded out as the sheet is dragged down (`AgentSheetChromeFade`).
    var topChromeOpacity: Double {
        isTopChromeCovered ? 0 : (agentSheetEdge?.chromeFade.terminal ?? 1)
    }

    var isTopChromeCovered: Bool {
        isTerminalInputCovered || isShortcutPalettePresented
            || isShortcutsSettingsPresented || shortcutEditorRequest != nil
            || attachmentPreviewRequest != nil || isAttachmentCameraPresented
            || terminalImagePreview.image != nil
    }

    /// With the experiment on, the terminal under the keyboard is covered in its background colour, up from the
    /// screen's bottom edge, so the keyboard has nothing moving behind it to blur. Only drawn: the terminal's frame,
    /// its rows and its scroll stay as they are.
    @ViewBuilder
    func keyboardBackdropCover() -> some View {
        let height = GhosttyKeyboardBackdropExperiment.coverHeight(
            isOn: isKeyboardBackdropSolid,
            isSelected: isSelected,
            keyboardOverlap: softwareKeyboardOverlapHeight
        )
        if height > 0 {
            presentation.terminalTheme.terminalSurfaceBackground
                .frame(height: height)
                .allowsHitTesting(false)
                .modifier(KeyboardBackdropCoverAccessibility())
        }
    }

    /// The focused pane is scrolled up, and nothing covers the terminal or stands in for it, such as the last
    /// screen kept while reconnecting.
    var isScrollToBottomButtonVisible: Bool {
        scrollToBottomTracker.isScrolledUp && isSelected
            && !isBottomChromeCovered && !isHoldingInput
    }

    func trackFocusedSurfaceScroll() {
        scrollToBottomTracker.track(
            model.focusedInputSurfaceID.flatMap { model.terminalManagedSurfaceLookup.managedSurface(for: $0) }
        )
    }

    var isTransientInputOwnerPresented: Bool {
        isExternalTextInputEditing
            || isFeedbackReportPresented
            || isAttachmentInputOwnerPresented
            || isShortcutsSettingsPresented
            || shortcutEditorRequest != nil
            || terminalCoverPhase.ownsTerminalInput
    }

    /// The agent's highlights, on the terminal in front only.
    var shownAgentHighlights: [AgentHighlight] {
        isSelected ? agentHighlights : []
    }

    /// Where each shown highlight's target is on this terminal, by highlight id.
    var shownAgentHighlightRegions: [String: AgentHighlightRegion] {
        var regions: [String: AgentHighlightRegion] = [:]
        for highlight in shownAgentHighlights {
            regions[highlight.id] = highlight.target.flatMap { model.agentHighlightRegion(for: $0) }
        }
        return regions
    }

    /// The outlines the shown highlights draw, wherever their targets are (`AgentOutline.onTerminal` picks the
    /// terminal's, and the voice screen takes the windows button's).
    var shownAgentOutlines: [AgentOutline] {
        AgentOutline.outlines(for: shownAgentHighlights, regions: shownAgentHighlightRegions)
    }

    /// The surface of each pane on screen a shown highlight targets, by tmux pane id.
    var shownAgentHighlightPanes: [String: UUID] {
        var panes: [String: UUID] = [:]
        for highlight in shownAgentHighlights {
            guard case .pane(let id) = highlight.target,
                  case .pane(let surface) = model.agentHighlightRegion(for: .pane(id))
            else { continue }
            panes[id] = surface
        }
        return panes
    }

    /// The panes the agent types into, by tmux pane id.
    var shownAgentTypingPanes: [String] {
        var seen: Set<String> = []
        return shownAgentHighlights.compactMap { highlight in
            guard highlight.isTyping, case .pane(let id) = highlight.target, seen.insert(id).inserted else { return nil }
            return id
        }
    }

    var agentDrawerPresentedPublisher: AnyPublisher<Bool, Never> {
        agentDrawerDocking?.isCoveringTerminal ?? Empty().eraseToAnyPublisher()
    }

    /// Runs `present` once the agent drawer, when up, has docked and gone: a second sheet can't come up while
    /// the drawer's is.
    func presentAfterDockingAgent(_ present: @escaping () -> Void) {
        if let agentDrawerDocking {
            agentDrawerDocking.presentAfterDocking(present)
        } else {
            present()
        }
    }

    /// Follows the external field's editing. When it starts, the terminal (or its composer) gives up the
    /// keyboard, so it doesn't take it back once the field is done with it.
    func updateExternalTextInputEditing(_ editing: Bool) {
        guard editing != isExternalTextInputEditing else { return }
        isExternalTextInputEditing = editing
        if editing, inputCoordinator.keyboardOwner != .none {
            inputCoordinator.dismissKeyboard()
        }
    }

#if DEBUG
    /// The terminal's bottom inset takes the toolbar row to be `GhosttyKeyboardChromeSizing.baselineHeight` tall
    /// (`GhosttyTerminalCoverModel.toolbarChromeHeight`); a row of another height would leave the terminal short of
    /// the toolbar or under it. The composer stands in the row's place, so only the row itself is checked.
    func checkToolbarRowHeight(_ height: CGFloat) {
        let expected = GhosttyKeyboardChromeSizing.baselineHeight
        guard !isActiveComposerPresented, height > 0, abs(height - expected) > 0.5 else { return }
        VoiceMuxLog.error(.terminal, "toolbar.heightMismatch", ["measured": height, "expected": expected])
    }
#endif

    /// The key window's height, which no keyboard or sheet changes; nil with no key window.
    @MainActor static var windowHeight: CGFloat? {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow?.bounds.height }
            .first
    }

    /// The window's own bottom inset, the home indicator's, which a keyboard never changes; nil with no key window.
    @MainActor static var windowSafeAreaBottom: CGFloat? {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow?.safeAreaInsets.bottom }
            .first
    }
}
