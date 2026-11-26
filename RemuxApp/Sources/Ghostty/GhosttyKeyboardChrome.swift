import SwiftUI

enum GhosttyKeyboardChromeMode: Equatable {
    case hidden
    case system

    var enablesSystemKeyboard: Bool {
        self == .system
    }

    func toggledKeyboard() -> Self {
        switch self {
        case .hidden:
            .system
        case .system:
            .hidden
        }
    }

    func applyingSystemKeyboardVisibility(_ isVisible: Bool) -> Self {
        if isVisible, self == .hidden {
            return .system
        }

        if !isVisible, self == .system {
            return .hidden
        }

        return self
    }
}

enum GhosttyKeyboardChromeSizing {
    static let dockButtonHeight: CGFloat = 38
    static let dockButtonWidth: CGFloat = 38
    static let compactDockButtonWidth: CGFloat = 35
    /// Every toolbar key is this wide, however many there are: the group fits as many as its width holds.
    static let toolbarKeyWidth: CGFloat = 44
    static let compactToolbarKeyWidth: CGFloat = 40

    /// How many fixed-width keys a page holds; three before the width is measured, as the settings group them.
    static func keysPerPage(width: CGFloat, keyWidth: CGFloat, spacing: CGFloat) -> Int {
        guard width > 0 else { return 3 }
        return max(1, Int(((width + spacing) / (keyWidth + spacing)).rounded(.down)))
    }

    /// Toolbar key labels, sized so every label fits a compact key without shrinking.
    static let keyLabelFontSize: CGFloat = 12
    /// The disc behind an armed or pressed key, smaller than the key at either width: it stays clear of the page
    /// dots under the keys, of a neighbouring armed key, and of the group's rounded ends.
    static let keyDiscDiameter: CGFloat = 32
    static let pageDotSize: CGFloat = 5
    static let pageDotSpacing: CGFloat = 6
    /// Lifts the dots so they sit one dot above the group's edge and further below the labels, a descender's
    /// worth further for one like "pgup": nearer the edge for every label, so they read as the group's.
    static let pageDotsOffset: CGFloat = -4.0 / 3
    static let controlGroupVerticalPadding: CGFloat = 4

    /// Fallback reservation before the bottom chrome reports its intrinsic
    /// height. Settled chrome subsequently owns its full measured footprint.
    static let baselineHeight = dockButtonHeight + (controlGroupVerticalPadding * 2)

    static func keyboardReplacementHeight(
        keyboardOverlapHeight: CGFloat,
        bottomSafeAreaHeight: CGFloat
    ) -> CGFloat {
        guard keyboardOverlapHeight.isFinite, keyboardOverlapHeight > 0 else {
            return 0
        }
        let safeAreaHeight = bottomSafeAreaHeight.isFinite ? max(0, bottomSafeAreaHeight) : 0
        return ceil(max(0, keyboardOverlapHeight - safeAreaHeight))
    }
}

struct GhosttyBottomChromeReservation: Equatable {
    private(set) var settledHeight: CGFloat = 0
    /// The last height rendered, transient or not.
    private(set) var lastRenderedHeight: CGFloat = 0
    /// Set when a transient phase ends and cleared by the next settled render, so `settleAfterTransient`
    /// adopts the last height only when nothing has rendered since.
    private(set) var isAwaitingRenderAfterTransient = false

    func layoutHeight(fallback: CGFloat) -> CGFloat {
        settledHeight > 0 ? settledHeight : fallback
    }

    @discardableResult
    mutating func observe(renderedHeight: CGFloat, isTransient: Bool) -> Bool {
        if renderedHeight.isFinite, renderedHeight > 0 { lastRenderedHeight = renderedHeight }
        guard !isTransient,
              renderedHeight.isFinite,
              renderedHeight > 0 else { return false }

        isAwaitingRenderAfterTransient = false
        let normalizedHeight = ceil(renderedHeight)
        guard settledHeight != normalizedHeight else { return false }
        settledHeight = normalizedHeight
        return true
    }

    /// Marks the end of a transient phase. The caller then waits for the chrome's next render, which clears
    /// this through `observe`, and calls `settleAfterTransient` only if none comes
    /// (`GhosttyBottomChromeSettleFallback`): the layout after the transient reports after the change that
    /// ended it, and that fresh height must win over one rendered during the transient.
    mutating func endTransient() {
        isAwaitingRenderAfterTransient = true
    }

    /// Adopts the last rendered height after `endTransient`, for a change (such as the agent's dock coming or
    /// going) that rendered while the height was held and won't render again. Does nothing once a settled
    /// render has come in since the transient ended.
    @discardableResult
    mutating func settleAfterTransient() -> Bool {
        guard isAwaitingRenderAfterTransient else { return false }
        return observe(renderedHeight: lastRenderedHeight, isTransient: false)
    }
}

/// Waits after a transient phase of the bottom chrome (dictation, the agent's dock or voice screen coming or
/// going while it lasts) for the chrome's next render, which `cancel` reports. A layout that renders the same
/// height as during the transient reports nothing, so if no render has come within `fallbackDelay` the
/// fallback settles on the last height by itself.
@MainActor final class GhosttyBottomChromeSettleFallback {
    /// Long enough for the layout after the transient to report, short enough not to show the held height.
    static let fallbackDelay: Duration = .milliseconds(120)

    private let sleep: @MainActor (Duration) async -> Void
    private var pending: Task<Void, Never>?

    init(sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    /// Runs `settle` after `fallbackDelay` unless `cancel` or another `arm` comes first.
    func arm(_ settle: @escaping @MainActor () -> Void) {
        pending?.cancel()
        pending = Task { @MainActor [weak self, sleep] in
            await sleep(Self.fallbackDelay)
            guard !Task.isCancelled else { return }
            self?.pending = nil
            settle()
        }
    }

    /// Drops the pending settle: the next render came, or a new transient began.
    func cancel() {
        pending?.cancel()
        pending = nil
    }
}

enum GhosttyKeyboardChromeAnimation {
    static let composerTransition = Animation.spring(
        response: 0.34,
        dampingFraction: 0.88,
        blendDuration: 0
    )
}

/// Which part of the terminal's chrome a `GhosttyKeyboardChrome` draws: the bar over the terminal's foot (the
/// keys, the agent's orb, the composer and keyboard buttons) or the one over its head (Home's close button, and
/// the sessions, tabs and panes buttons).
enum GhosttyKeyboardChromeSection: Equatable {
    case bottom
    case top
}

struct GhosttyKeyboardChrome<ComposerContent: View>: View {
    var section: GhosttyKeyboardChromeSection = .bottom
    let keyboardMode: GhosttyKeyboardChromeMode
    let isEnabled: Bool
    let isInteractionLocked: Bool
    let isCompact: Bool
    let armedModifiers: ShortcutModifiers
    let toolbarKeys: TerminalToolbarKeys
    /// The key page on show; the key group swipes between pages when there is more than one.
    @Binding var toolbarKeyPage: Int
    /// Whether the terminal is in front: Home only fades a terminal out, so the toolbar stays in place behind it.
    let isOnScreen: Bool
    let topLevelNoun: GhosttyTopLevelNoun
    let selectedWindowIndex: Int?
    let windowCount: Int
    let paneCount: Int
    /// A popup holds the tab on screen: its tabs and panes are inert until it closes, as Herdr's client
    /// keeps its tab bar visible but inert under a popup.
    let isNavigationHeldByPopup: Bool
    let isComposerPresented: Bool
    let onShowSessions: () -> Void
    let onShowLibrary: () -> Void
    /// The state of the agents waiting out of sight, which the Home button's dot shows. Read as the toolbar
    /// is drawn, so the dot follows both the agents and the tab on screen.
    var waitingAgentStatus: () -> TerminalAgentStatus? = { nil }
    let onShowWindows: () -> Void
    let onShowPanes: () -> Void
    let onOpenComposer: () -> Void
    let onToggleKeyboard: () -> Void
    let onToggleModifier: (ShortcutModifiers) -> Void
    let onShowShortcuts: () -> Void
    let sendKey: (GhosttySurfaceKeyEvent) -> Bool
    let composerContent: () -> ComposerContent
    var allowsTerminalKeys = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// What the agent's highlights call the tab of the window on screen.
    @Environment(\.agentShownWindowKey) private var agentShownWindowKey
    /// Set once the first-time glide has played, or once a swipe has found the other pages without it.
    @AppStorage("terminal.toolbar.pagesGlideShown") private var pagesGlideShown = false
    /// The first-time glide's sideways shift, 0 at rest.
    @State private var glideOffset: CGFloat = 0

    /// UI tests run without the glide, which would move keys under their taps, unless a test asks for it.
    private static var playsFirstTimeGlide: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["REMUX_UI_TESTING"] != "1" || environment["REMUX_UI_TEST_TOOLBAR_GLIDE"] == "1"
    }

    /// The key group's width inside its glass, measured, for the width of a page of keys.
    @State private var keyAreaWidth: CGFloat = 0

    var body: some View {
        Group {
            switch section {
            case .bottom: selectorRow
            case .top: topRow
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { Haptic.prewarmChromeFeedback() }
    }

    /// Home's close button on the leading edge, the sessions, tabs and panes buttons on the trailing one.
    private var topRow: some View {
        let row = HStack(spacing: isCompact ? 6 : 10) {
            homeButton
            Spacer(minLength: 0)
            navigationControls
        }
        .frame(maxWidth: .infinity)
        // No GlassEffectContainer: it dims each group's hairline, and the dock above draws its own at full strength.
        return row
    }

    /// Home, as the ✕ the terminal's sheets close with, in a glass disc the height of the toolbar's groups.
    private var homeButton: some View {
        let waiting = waitingAgentStatus()
        let diameter = GhosttyKeyboardChromeSizing.dockButtonHeight + GhosttyKeyboardChromeSizing.controlGroupVerticalPadding * 2
        return GhosttyKeyboardChromeDockButton(
            systemName: "xmark",
            badge: nil,
            dot: waiting,
            width: diameter,
            height: diameter,
            accessibilityLabel: "Home",
            accessibilityValue: waiting.map { "An agent is \($0.word)" },
            accessibilityHint: "Open the Remux library.",
            accessibilityIdentifier: "terminal.home",
            isEnabled: !isInteractionLocked,
            action: onShowLibrary
        )
        .ghosttyChromeGlass(in: Circle(), isInteractive: true)
    }

    @ViewBuilder
    private var selectorRow: some View {
        if isComposerPresented {
            composerSelectorRow
        } else {
            standardSelectorRowContainer
        }
    }

    private var standardSelectorRowContainer: some View {
        standardSelectorRow
    }

    /// The keys fill what the orb, composer and keyboard buttons leave; the navigation is in the top row.
    private var standardSelectorRow: some View {
        HStack(spacing: isCompact ? 6 : 10) {
            terminalKeyControls
            inputControls
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private var composerSelectorRow: some View {
        composerContent()
            .frame(maxWidth: .infinity)
            .transition(.opacity)
    }

    private var navigationControls: some View {
        controlGroup {
            HStack(spacing: isCompact ? 1 : 2) {
                GhosttyKeyboardChromeDockButton(
                    systemName: "rectangle.stack",
                    badge: nil,
                    width: dockButtonWidth,
                    height: GhosttyKeyboardChromeSizing.dockButtonHeight,
                    accessibilityLabel: "Sessions",
                    accessibilityHint: "Switch active sessions, resume recent or available sessions, or create a new session.",
                    accessibilityIdentifier: "terminal.sessions",
                    isEnabled: !isInteractionLocked,
                    action: onShowSessions
                )

                GhosttyKeyboardChromeDockButton(
                    systemName: "rectangle.on.rectangle",
                    badge: windowBadge,
                    width: dockButtonWidth,
                    height: GhosttyKeyboardChromeSizing.dockButtonHeight,
                    accessibilityLabel: windowAccessibilityLabel,
                    accessibilityHint: navigation.tabsHint,
                    accessibilityIdentifier: "terminal.windows",
                    isEnabled: navigation.isTabsEnabled,
                    action: onShowWindows
                )
                // The tab of every window: of the one on screen for the agent's actions on it, and of the others
                // for its approvals there.
                .agentWindowFrame(agentShownWindowKey)
                .agentHighlightAnchor(AgentHighlightAnchorKey.windowsButton)

                GhosttyKeyboardChromeDockButton(
                    systemName: "square.split.2x1",
                    badge: paneBadge,
                    width: dockButtonWidth,
                    height: GhosttyKeyboardChromeSizing.dockButtonHeight,
                    accessibilityLabel: paneAccessibilityLabel,
                    accessibilityHint: navigation.panesHint,
                    accessibilityIdentifier: "terminal.panes",
                    isEnabled: navigation.isPanesEnabled,
                    action: onShowPanes
                )
            }
        }
    }

    @ViewBuilder
    private var terminalKeyControls: some View {
        let pages = displayedKeyPages
        if pages.count == 1 {
            controlGroup {
                keyPage(pages[0])
                    .frame(maxWidth: .infinity)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { updateKeyAreaWidth($0) }
            }
        } else {
            // The dots are part of the group's content, under the keys in its bottom padding: drawn outside the
            // glass, the glass container leaves them out.
            controlGroup {
                pagedKeys(pages)
                    .frame(maxWidth: .infinity)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { updateKeyAreaWidth($0) }
                    // While a key on the page on show is armed the dots step aside, so its disc has the room.
                    .overlay(alignment: .bottom) {
                        keyPageDots(pages)
                            .offset(y: GhosttyKeyboardChromeSizing.pageDotsOffset)
                            .opacity(shownPageHoldsArmedKey(pages) ? 0 : 1)
                            .animation(.easeOut(duration: 0.15), value: armedModifiers)
                    }
            }
            .task(id: isReadyForGlide) {
                guard Self.playsFirstTimeGlide, isReadyForGlide, !pagesGlideShown else { return }
                // A moment after the terminal settles in front, so the glide is seen rather than lost in the change.
                try? await Task.sleep(for: .milliseconds(850))
                guard !Task.isCancelled else { return }
                glideTowardNextPage()
            }
        }
    }

    /// The glide waits for keys that answer: while a session opens they are dimmed, and the spinner has the attention.
    private var isReadyForGlide: Bool {
        isOnScreen && areTerminalKeysUsable
    }

    private var areTerminalKeysUsable: Bool {
        isEnabled && allowsTerminalKeys && !isInteractionLocked
    }

    /// The first time the keys have another page, they glide toward it and back, once, to show there's more. With
    /// Reduce Motion they stay still and the dots show the pages alone. Nothing vibrates: nobody is touching the
    /// phone when it plays.
    private func glideTowardNextPage() {
        guard !pagesGlideShown, toolbarKeyPage == 0 else { return }
        pagesGlideShown = true
        guard !reduceMotion else { return }
        Task { @MainActor in
            withAnimation(.easeOut(duration: 0.32)) { glideOffset = -22 }
            try? await Task.sleep(for: .milliseconds(560))
            withAnimation(.spring(response: 0.42, dampingFraction: 0.72)) { glideOffset = 0 }
        }
    }

    /// Whole points only, and nothing narrower than a key: a width caught mid-animation would regroup the keys,
    /// which moves the group and measures it again.
    private func updateKeyAreaWidth(_ width: CGFloat) {
        let width = width.rounded(.down)
        guard width >= toolbarKeyWidth, abs(width - keyAreaWidth) >= 1 else { return }
        keyAreaWidth = width
    }

    /// The settings' keys in their order, regrouped into as many fixed-width keys as the group's width holds.
    private var displayedKeyPages: [DisplayedKeyPage] {
        let keys = toolbarKeys.values
        let perPage = GhosttyKeyboardChromeSizing.keysPerPage(width: keyAreaWidth, keyWidth: toolbarKeyWidth, spacing: keySpacing)
        return stride(from: 0, to: keys.count, by: perPage).map { start in
            DisplayedKeyPage(start: start, values: Array(keys[start..<min(start + perPage, keys.count)]))
        }
    }

    private var toolbarKeyWidth: CGFloat {
        isCompact ? GhosttyKeyboardChromeSizing.compactToolbarKeyWidth : GhosttyKeyboardChromeSizing.toolbarKeyWidth
    }

    private func shownPageIndex(_ pages: [DisplayedKeyPage]) -> Int {
        min(max(toolbarKeyPage, 0), pages.count - 1)
    }

    private func shownPageHoldsArmedKey(_ pages: [DisplayedKeyPage]) -> Bool {
        pages[shownPageIndex(pages)].values.contains { key in key.modifier.map(armedModifiers.contains) ?? false }
    }

    /// One page's keys. The first key of every page opens Shortcuts when held, so that stays one place
    /// whichever page is on show.
    private func keyPage(_ page: DisplayedKeyPage) -> some View {
        HStack(spacing: keySpacing) {
            ForEach(Array(page.values.enumerated()), id: \.offset) { slot, key in
                let isArmed = key.modifier.map(armedModifiers.contains) ?? false
                accessoryKey(
                    title: key.toolbarTitle,
                    accessibilityLabel: key.settingsTitle,
                    accessibilityHint: toolbarKeyAccessibilityHint(key),
                    accessibilityIdentifier: "terminal.toolbar-key.\(page.start + slot)",
                    accessibilityValue: isArmed ? "Armed" : nil,
                    isArmed: isArmed,
                    onLongPress: slot == 0 ? onShowShortcuts : nil
                ) {
                    activateToolbarKey(key)
                }
            }
        }
    }

    /// The pages side by side, one on show; a swipe moves a whole page and stops on it.
    private func pagedKeys(_ pages: [DisplayedKeyPage]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(pages.indices, id: \.self) { index in
                    keyPage(pages[index])
                        .frame(width: keyPageWidth)
                        .id(index)
                }
            }
            .offset(x: glideOffset)
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollIndicators(.hidden)
        .scrollPosition(id: shownKeyPage(count: pages.count))
        .frame(width: keyPageWidth)
        .accessibilityIdentifier("terminal.toolbar-keys")
    }

    private func shownKeyPage(count: Int) -> Binding<Int?> {
        Binding(
            get: { min(max(toolbarKeyPage, 0), count - 1) },
            set: { page in
                guard let page, page != toolbarKeyPage else { return }
                toolbarKeyPage = page
                pagesGlideShown = true
                Haptic.selection()
            }
        )
    }

    /// A dot per page under the keys, in the proportions of iOS's page dots, the page on show brighter, both
    /// quieter than the labels.
    private func keyPageDots(_ pages: [DisplayedKeyPage]) -> some View {
        let shown = shownPageIndex(pages)
        let size = GhosttyKeyboardChromeSizing.pageDotSize
        return HStack(spacing: GhosttyKeyboardChromeSizing.pageDotSpacing) {
            ForEach(pages.indices, id: \.self) { index in
                Circle()
                    .fill(GhosttyPhoneChromePalette.chromeForeground.opacity(index == shown ? 0.75 : 0.75 * 0.45))
                    .frame(width: size, height: size)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var keySpacing: CGFloat {
        isCompact ? 1 : 2
    }

    /// A page of keys: the key group's measured width, or three keys' width before it is measured.
    private var keyPageWidth: CGFloat {
        keyAreaWidth > 0 ? keyAreaWidth : toolbarKeyWidth * 3 + keySpacing * 2
    }

    private var inputControls: some View {
        controlGroup {
            HStack(spacing: isCompact ? 1 : 2) {
                // The agent's orb, where Home was; Home is the top row's ✕.
                AgentToolbarLaunchSlot(width: dockButtonWidth, height: GhosttyKeyboardChromeSizing.dockButtonHeight)

                composerButton
                keyboardToggleButton
            }
        }
    }

    private var composerButton: some View {
        GhosttyKeyboardChromeDockButton(
            systemName: "square.and.pencil",
            badge: nil,
            width: dockButtonWidth,
            height: GhosttyKeyboardChromeSizing.dockButtonHeight,
            accessibilityLabel: "Open composer",
            accessibilityHint: "Prepare an editable message before sending it to the terminal.",
            accessibilityIdentifier: "terminal.composer.toggle",
            isEnabled: !isInteractionLocked,
            action: onOpenComposer
        )
    }

    /// The icon shows what a tap does, using iOS's own hide-keyboard symbol while the keyboard is up. The active fill
    /// stays with armed keys such as Control, so an open keyboard doesn't light the toolbar.
    private var keyboardToggleButton: some View {
        GhosttyKeyboardChromeDockButton(
            systemName: keyboardMode == .hidden ? "keyboard" : "keyboard.chevron.compact.down",
            badge: nil,
            width: dockButtonWidth,
            height: GhosttyKeyboardChromeSizing.dockButtonHeight,
            accessibilityLabel: keyboardMode == .hidden ? "Show keyboard controls" : "Hide keyboard controls",
            accessibilityHint: nil,
            accessibilityIdentifier: "terminal.keyboard",
            isEnabled: isEnabled,
            action: onToggleKeyboard
        )
    }

    private func controlGroup<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, isCompact ? 3 : 5)
            .padding(.vertical, GhosttyKeyboardChromeSizing.controlGroupVerticalPadding)
            .ghosttyToolbarGroupSurface()
    }

    private func accessoryKey(
        title: String,
        accessibilityLabel: String,
        accessibilityHint: String? = nil,
        accessibilityIdentifier: String,
        accessibilityValue: String? = nil,
        isArmed: Bool = false,
        onLongPress: (() -> Void)? = nil,
        action: @escaping () -> Bool
    ) -> some View {
        GhosttyKeyboardKeyButton(
            title: title,
            accessibilityLabel: accessibilityLabel,
            accessibilityHint: accessibilityHint,
            accessibilityIdentifier: accessibilityIdentifier,
            accessibilityValue: accessibilityValue,
            fontSize: GhosttyKeyboardChromeSizing.keyLabelFontSize,
            width: toolbarKeyWidth,
            height: GhosttyKeyboardChromeSizing.dockButtonHeight,
            isArmed: isArmed,
            isEnabled: areTerminalKeysUsable,
            onLongPress: onLongPress,
            action: action
        )
    }

    private func activateToolbarKey(_ key: TerminalToolbarKey) -> Bool {
        if let modifier = key.modifier {
            onToggleModifier(modifier)
            return true
        }

        guard let shortcutKey = key.shortcutKey else { return false }
        return sendKey(.init(keyCode: shortcutKey.ghosttyKeyCode, mods: key.shortcutModifiers.ghosttyModifiers))
    }

    private func toolbarKeyAccessibilityHint(_ key: TerminalToolbarKey) -> String {
        if key.modifier != nil {
            return "Arms \(key.settingsTitle) for the next terminal input."
        }
        return "Sends \(key.settingsTitle) to the terminal."
    }

    private var dockButtonWidth: CGFloat {
        isCompact
            ? GhosttyKeyboardChromeSizing.compactDockButtonWidth
            : GhosttyKeyboardChromeSizing.dockButtonWidth
    }

    private var navigation: GhosttyKeyboardChromeNavigation {
        GhosttyKeyboardChromeNavigation(
            isEnabled: isEnabled && !isInteractionLocked,
            isHeldByPopup: isNavigationHeldByPopup,
            windowCount: windowCount,
            paneCount: paneCount
        )
    }

    private var windowAccessibilityLabel: String {
        guard windowCount > 0 else { return topLevelNoun.plural }
        return "\(topLevelNoun.singular) \(displayIndex(selectedWindowIndex, count: windowCount)) of \(windowCount)"
    }

    private var windowBadge: String? {
        guard windowCount > 1 else { return nil }
        return "\(displayIndex(selectedWindowIndex, count: windowCount))"
    }


    private var paneBadge: String? {
        guard paneCount > 1 else { return nil }
        return paneCount < 100 ? "\(paneCount)" : "99+"
    }

    private var paneAccessibilityLabel: String {
        guard paneCount > 0 else { return "Panes" }
        return "Panes, \(paneCount) \(paneCount == 1 ? "pane" : "panes")"
    }

    private func displayIndex(_ index: Int?, count: Int) -> Int {
        min(max((index ?? 0) + 1, 1), max(count, 1))
    }
}

/// Whether the toolbar's Tabs and Panes buttons work, and what each says it does.
struct GhosttyKeyboardChromeNavigation: Equatable {
    let isTabsEnabled: Bool
    let isPanesEnabled: Bool
    let tabsHint: String
    let panesHint: String

    static let heldByPopupHint = "Unavailable while a popup is open."

    /// `isEnabled`: the terminal takes input and nothing holds the chrome. A popup over the tab holds both
    /// buttons, which stay visible, dimmed and say why.
    init(isEnabled: Bool, isHeldByPopup: Bool, windowCount: Int, paneCount: Int) {
        isTabsEnabled = isEnabled && !isHeldByPopup && windowCount > 0
        isPanesEnabled = isEnabled && !isHeldByPopup && paneCount > 0
        tabsHint = isHeldByPopup ? Self.heldByPopupHint : windowCount > 1 ? "switch or create" : "create"
        panesHint = isHeldByPopup ? Self.heldByPopupHint : paneCount > 1 ? "switch or split" : "split or stack"
    }
}

private struct GhosttyKeyboardChromeDockButton: View {
    /// The dot is the size of the agent dot on a tab's tile, in the place of a button's count.
    private static let dotDiameter: CGFloat = 7
    private static let dotBox: CGFloat = 12.5
    /// What is cut from the symbol around the dot, so the two don't touch.
    private static let dotClearance: CGFloat = 1.5

    let systemName: String
    let badge: String?
    /// An agent's state, shown as its dot where a count would be.
    var dot: TerminalAgentStatus?
    let width: CGFloat
    let height: CGFloat
    let accessibilityLabel: String
    var accessibilityValue: String?
    let accessibilityHint: String?
    let accessibilityIdentifier: String
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                ZStack {
                    Image(systemName: systemName)
                        .font(.system(size: 16.5, weight: .semibold))
                        .symbolRenderingMode(.monochrome)
                        .contentTransition(.symbolEffect(.replace))

                    if dot != nil {
                        Circle()
                            .frame(
                                width: Self.dotDiameter + 2 * Self.dotClearance,
                                height: Self.dotDiameter + 2 * Self.dotClearance
                            )
                            .dockCorner(box: Self.dotBox)
                            .blendMode(.destinationOut)
                    }
                }
                .compositingGroup()

                if let badge {
                    dockBadge(badge)
                }
                if let dot {
                    TerminalAgentDot(status: dot, size: Self.dotDiameter)
                        .dockCorner(box: Self.dotBox)
                }
            }
        }
        .buttonStyle(GhosttyChromeDockButtonStyle(
            isEnabled: isEnabled,
            width: width,
            height: height
        ))
        .disabled(!isEnabled)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue ?? "")
        .accessibilityHint(accessibilityHint ?? "")
        .accessibilityIdentifier(accessibilityIdentifier)
    }

    private func dockBadge(_ value: String) -> some View {
        let horizontalPadding: CGFloat = value.count > 1 ? 3 : 0

        return Text(value)
            .font(RemuxFont.fixed(8, weight: .semibold)).monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .foregroundStyle(AgentAccent.onFill)
            .frame(minWidth: 12.5, minHeight: 12.5)
            .padding(.horizontal, horizontalPadding)
            .background(AgentAccent.fill, in: Capsule())
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(.top, 4)
            .padding(.trailing, 4)
    }
}

private extension View {
    /// Centres the view where a dock button's count sits: in a box of `box` points, 4 points in from the
    /// button's top and trailing edges.
    func dockCorner(box: CGFloat) -> some View {
        frame(width: box, height: box)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(.top, 4)
            .padding(.trailing, 4)
    }
}

private struct GhosttyKeyboardKeyButton: View {
    /// How long a key is held to open Shortcuts: as long as iOS's own controls that act on a tap and open a menu on a
    /// hold, such as a button with a menu.
    static let holdDuration = 0.4

    let title: String
    let accessibilityLabel: String
    let accessibilityHint: String?
    let accessibilityIdentifier: String
    let accessibilityValue: String?
    var fontSize: CGFloat = 13
    var width: CGFloat = GhosttyKeyboardChromeSizing.dockButtonWidth
    /// Grows past `width` to share the group's width with its neighbours.
    var fills = false
    var height: CGFloat = GhosttyKeyboardChromeSizing.dockButtonHeight
    var isArmed = false
    let isEnabled: Bool
    var onLongPress: (() -> Void)?
    let action: () -> Bool

    @State private var isPressed = false
    /// Set when the hold fired, so lifting the finger afterwards isn't also a tap.
    @State private var didHold = false
    private let discDiameter = GhosttyKeyboardChromeSizing.keyDiscDiameter

    var body: some View {
        Text(title)
            .font(RemuxFont.fixed(fontSize, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(isArmed ? GhosttyPhoneChromePalette.armedKeyLabel : GhosttyPhoneChromePalette.chromeForeground)
            .frame(minWidth: width, maxWidth: fills ? .infinity : width, minHeight: height, maxHeight: height)
            .background {
                if isArmed {
                    Circle()
                        .fill(GhosttyPhoneChromePalette.armedKeyFill)
                        .frame(width: discDiameter, height: discDiameter)
                }
            }
            .ghosttyToolbarButtonSurface(
                isPressed: isPressed,
                isEnabled: isEnabled,
                diameter: discDiameter
            )
            .scaleEffect(isPressed && isEnabled ? 0.96 : 1)
            // Dimmed as one image, so a disabled button's symbol doesn't show through its badge or surface.
            .compositingGroup()
            .opacity(isEnabled ? 1 : 0.42)
            .contentShape(Rectangle())
            .accessibilityLabel(accessibilityLabel)
            .accessibilityHint(accessibilityHint ?? "")
            .accessibilityValue(accessibilityValue ?? "")
            .accessibilityIdentifier(accessibilityIdentifier)
            .accessibilityAddTraits(.isButton)
            .accessibilityActions {
                if isEnabled, let onLongPress {
                    Button("Open Shortcuts", action: onLongPress)
                }
            }
            .onTapGesture {
                guard isEnabled else { return }
                isPressed = false
                if didHold {
                    didHold = false
                    return
                }
                // A key that opens Shortcuts when held clicks as its tap lands, not at touch-down, so a hold plays a
                // single beat as Shortcuts opens, the way iOS's own tap-or-hold buttons give nothing at touch-down.
                if onLongPress != nil {
                    Haptic.keyboardPress()
                }
                _ = action()
            }
            // The press feedback comes from a UIKit recognizer: in the page scroll view a SwiftUI press would report
            // the finger only after the scroll view's touch delay, and only on lifting for a quick tap, so the click
            // and the pressed look would trail the touch. A recognizer sees the touch at once, and a swipe still
            // turns the page.
            .gesture(
                GhosttyKeyPressGesture(maximumDistance: 18) { pressing in
                    guard isEnabled else {
                        isPressed = false
                        return
                    }
                    if pressing {
                        didHold = false
                        if onLongPress == nil {
                            Haptic.keyboardPress()
                        } else {
                            Haptic.prepareKeyHold()
                        }
                    }
                    isPressed = pressing
                }
            )
            // The hold runs beside the tap rather than after it: chained after a tap, SwiftUI holds a long press back
            // about a quarter of a second longer than its own duration.
            .simultaneousGesture(
                LongPressGesture(minimumDuration: Self.holdDuration, maximumDistance: 18)
                    .onEnded { _ in
                        guard isEnabled, let onLongPress else { return }
                        didHold = true
                        Haptic.keyHold()
                        onLongPress()
                    }
            )
            .disabled(!isEnabled)
    }
}

/// Reports a finger going down on the view at once, and lifting or travelling past `maximumDistance`. Other gestures,
/// the page scroll view's swipe among them, recognize alongside it.
private struct GhosttyKeyPressGesture: UIGestureRecognizerRepresentable {
    let maximumDistance: CGFloat
    let onChange: (Bool) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var start: CGPoint = .zero
        var isPressed = false

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = 0
        recognizer.allowableMovement = .greatestFiniteMagnitude
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesEnded = false
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        let coordinator = context.coordinator
        let point = recognizer.location(in: nil)
        switch recognizer.state {
        case .began:
            coordinator.start = point
            coordinator.isPressed = true
            onChange(true)
        case .changed:
            let distance = hypot(point.x - coordinator.start.x, point.y - coordinator.start.y)
            if coordinator.isPressed, distance > maximumDistance {
                coordinator.isPressed = false
                onChange(false)
            }
        default:
            if coordinator.isPressed {
                coordinator.isPressed = false
                onChange(false)
            }
        }
    }
}

private struct GhosttyChromePressBody<Content: View>: View {
    let isPressed: Bool
    let isEnabled: Bool
    let onPressDown: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var lastPressed = false

    var body: some View {
        content()
            .scaleEffect(isPressed && isEnabled ? 0.96 : 1)
            // Dimmed as one image, so a disabled button's symbol doesn't show through its badge or surface.
            .compositingGroup()
            .opacity(isEnabled ? 1 : 0.42)
            .onChange(of: isPressed) { _, nowPressed in
                let wasPressed = lastPressed
                lastPressed = nowPressed
                guard isEnabled, nowPressed, !wasPressed else { return }
                onPressDown()
            }
    }
}

private struct GhosttyChromeDockButtonStyle: ButtonStyle {
    let isEnabled: Bool
    let width: CGFloat
    let height: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        GhosttyChromePressBody(
            isPressed: configuration.isPressed,
            isEnabled: isEnabled,
            onPressDown: { Haptic.chromeControlPress() }
        ) {
            configuration.label
                .foregroundStyle(GhosttyPhoneChromePalette.chromeForeground)
                .frame(width: width, height: height)
                .ghosttyToolbarButtonSurface(isPressed: configuration.isPressed, isEnabled: isEnabled)
                .contentShape(Rectangle())
        }
    }
}

extension View {
    /// The toolbar's glass: tinted Liquid Glass with its hairline and shadow, or a solid fill before iOS 26.
    /// `isInteractive` lets the glass answer touches, as the toolbar's buttons do.
    @ViewBuilder
    func ghosttyChromeGlass<S: InsettableShape>(in shape: S, isInteractive: Bool) -> some View {
        if #available(iOS 26.0, *) {
            self
                .glassEffect(
                    .regular
                        .tint(GhosttyPhoneChromePalette.toolbarGlassTint)
                        .interactive(isInteractive),
                    in: shape
                )
                .overlay {
                    shape.strokeBorder(
                        GhosttyPhoneChromePalette.toolbarGlassStroke,
                        lineWidth: 0.75
                    )
                }
                .shadow(color: GhosttyPhoneChromePalette.toolbarGlassShadow, radius: 13, y: 7)
        } else {
            self
                .background(GhosttyPhoneChromePalette.toolbarFallbackFill, in: shape)
                .overlay {
                    shape.strokeBorder(
                        GhosttyPhoneChromePalette.toolbarStroke,
                        lineWidth: 1
                    )
                }
                .shadow(color: GhosttyPhoneChromePalette.toolbarShadow, radius: 8, y: 4)
        }
    }
}

private extension View {
    func ghosttyToolbarGroupSurface() -> some View {
        ghosttyChromeGlass(in: Capsule(), isInteractive: true)
    }

    /// The press feedback every toolbar button shares: a faint disc while a finger is down, filling the button
    /// unless `diameter` sizes it.
    func ghosttyToolbarButtonSurface(isPressed: Bool, isEnabled: Bool, diameter: CGFloat? = nil) -> some View {
        overlay {
            Circle()
                .fill(isPressed && isEnabled ? GhosttyPhoneChromePalette.toolbarButtonPressedFill : Color.clear)
                .frame(width: diameter, height: diameter)
        }
    }
}

enum GhosttyPhoneChromePalette {
    static let screenBackground = Color(red: 0.18, green: 0.20, blue: 0.24)
    static let tray = screenBackground
    static let dock = Color(red: 0.15, green: 0.16, blue: 0.20)
    static let groupSurface = Color(red: 0.14, green: 0.15, blue: 0.19)
    static let pill = Color(red: 0.23, green: 0.25, blue: 0.30)
    static let keySurface = Color(red: 0.22, green: 0.24, blue: 0.30)
    static let keySurfacePressed = Color(red: 0.30, green: 0.32, blue: 0.39)
    static let keySurfaceActivePressedOverlay = Color.black.opacity(0.12)
    static let chromeControlPressedOverlay = Color.white.opacity(0.10)
    static let chromeForeground = Color.primary.opacity(0.84)
    static let chromeSecondaryForeground = Color.secondary.opacity(0.78)
    static let toolbarGlassTint = Color.primary.opacity(0.065)
    static let toolbarGlassStroke = Color.primary.opacity(0.16)
    static let toolbarGlassShadow = Color.black.opacity(0.16)
    static let toolbarFallbackFill = Color(uiColor: .secondarySystemBackground).opacity(0.88)
    static let toolbarStroke = Color.primary.opacity(0.12)
    static let toolbarShadow = Color.black.opacity(0.18)
    static let toolbarButtonPressedFill = Color.primary.opacity(0.08)
    /// An armed key reads like the keyboard's latched Shift: a light disc with a dark label in dark, the reverse in
    /// light.
    static let armedKeyFill = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? .white : UIColor(white: 0.11, alpha: 1)
    })
    static let armedKeyLabel = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.11, alpha: 1) : .white
    })

    static let uiBackground = UIColor(
        red: 0.18,
        green: 0.20,
        blue: 0.24,
        alpha: 1.0
    )
}

extension View {
    func ghosttyTerminalChromePresentation(_ theme: TerminalTheme) -> some View {
        remuxAppTheme(theme)
    }
}

/// One page of the toolbar's keys as shown; `start` numbers its keys across pages.
private struct DisplayedKeyPage {
    let start: Int
    let values: [TerminalToolbarKey]
}
