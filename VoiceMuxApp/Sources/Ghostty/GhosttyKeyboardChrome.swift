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

/// Touch room either side of a toolbar control, outside its drawn size (`GhosttyKeyboardChromeSizing.touchInsets`).
struct GhosttyTouchInsets: Equatable {
    var leading: CGFloat
    var trailing: CGFloat

    static let zero = GhosttyTouchInsets(leading: 0, trailing: 0)

    /// How far a row's touch areas reach past its group's `edge` padding, on each side: laid out with a negative
    /// padding, so the group's glass keeps its size.
    static func overflow(_ insets: [GhosttyTouchInsets], edge: CGFloat) -> (leading: CGFloat, trailing: CGFloat) {
        (max(0, (insets.first?.leading ?? edge) - edge), max(0, (insets.last?.trailing ?? edge) - edge))
    }
}

extension View {
    /// Lays out a row of controls whose touch areas include the group's padding: the row is as wide as the
    /// controls and that padding, while the end controls' touch areas reach `overflow` past it.
    func ghosttyTouchOverflow(_ overflow: (leading: CGFloat, trailing: CGFloat)) -> some View {
        padding(.leading, -overflow.leading).padding(.trailing, -overflow.trailing)
    }
}

enum GhosttyKeyboardChromeSizing {
    static let dockButtonHeight: CGFloat = 38
    static let dockButtonWidth: CGFloat = 38
    static let compactDockButtonWidth: CGFloat = 35
    /// Every toolbar key is this wide, however many there are: the group fits as many as its width holds.
    static let toolbarKeyWidth: CGFloat = 44
    static let compactToolbarKeyWidth: CGFloat = 40

    /// The least a control's touch area should be across and high: iOS's own minimum.
    static let minimumTouchTarget: CGFloat = 44

    /// The room beside each of a group's controls that takes its touches, so the group has no dead strips: half
    /// the gap to each neighbour, and at either end the group's padding. An end control narrower than
    /// `minimumTouchTarget` reaches past the group's edge (`GhosttyTouchInsets.overflow`) until it is that wide.
    /// The controls keep their size and places; only what a touch finds grows.
    static func touchInsets(widths: [CGFloat], spacing: CGFloat, edge: CGFloat) -> [GhosttyTouchInsets] {
        guard !widths.isEmpty else { return [] }
        let half = spacing / 2
        if widths.count == 1 {
            let side = max(edge, (minimumTouchTarget - widths[0]) / 2)
            return [GhosttyTouchInsets(leading: side, trailing: side)]
        }
        return widths.indices.map { index in
            let leading = index == 0 ? max(edge, minimumTouchTarget - widths[index] - half) : half
            let trailing = index == widths.count - 1 ? max(edge, minimumTouchTarget - widths[index] - half) : half
            return GhosttyTouchInsets(leading: leading, trailing: trailing)
        }
    }

    /// How many fixed-width keys a page holds; three before the width is measured, as the settings group them.
    static func keysPerPage(width: CGFloat, keyWidth: CGFloat, spacing: CGFloat) -> Int {
        guard width > 0 else { return 3 }
        return max(1, Int(((width + spacing) / (keyWidth + spacing)).rounded(.down)))
    }

    /// Pages of items of the given widths, in order: each holds as many as fit `width` with `spacing` between
    /// them, and an item wider than a page has one to itself. Before the width is measured, three to a page.
    /// With every item a key's width this is `keysPerPage` to a page.
    static func toolbarPages(itemWidths: [CGFloat], width: CGFloat, spacing: CGFloat) -> [Range<Int>] {
        guard width > 0 else {
            return stride(from: 0, to: itemWidths.count, by: 3).map { $0..<min($0 + 3, itemWidths.count) }
        }
        var pages: [Range<Int>] = []
        var start = 0
        var used: CGFloat = 0
        for (index, itemWidth) in itemWidths.enumerated() {
            let needed = index == start ? itemWidth : used + spacing + itemWidth
            if index > start, needed > width {
                pages.append(start..<index)
                start = index
                used = itemWidth
            } else {
                used = needed
            }
        }
        if start < itemWidths.count { pages.append(start..<itemWidths.count) }
        return pages
    }

    /// The key group's width with nothing to spare: its items, the gaps between them and its padding either side.
    /// The group is this wide when it fits; narrower, it takes the room it has and its keys page.
    static func keyGroupNaturalWidth(itemWidths: [CGFloat], spacing: CGFloat, padding: CGFloat) -> CGFloat {
        itemWidths.reduce(0, +) + spacing * CGFloat(max(0, itemWidths.count - 1)) + padding * 2
    }

    /// The most characters of a text label a toolbar item grows to show; a longer one is cut short.
    static let toolbarLabelMaxCharacters = 16
    /// The gap between a menu's label and its chevron.
    static let toolbarMenuChevronSpacing: CGFloat = 3
    /// Room for a menu's chevron beside its label: the 9 pt chevron and the gap before it.
    static let toolbarMenuChevronWidth: CGFloat = 9 + toolbarMenuChevronSpacing
    /// Room either side of a text label wider than a key.
    static let toolbarLabelPadding: CGFloat = 8

    /// A key keeps its fixed width under its own glyph or title, so the built-in toolbar looks as it always has.
    /// A text label (an alias, a shortcut, a key tmux relabels, a menu) is at least a key wide and grows to fit, up
    /// to `toolbarLabelMaxCharacters` characters; a menu's chevron takes room beside it. `measure` is the label
    /// font's width of a string.
    static func toolbarItemWidth(
        _ item: InputSurfaceItem,
        keyWidth: CGFloat,
        measure: (String) -> CGFloat
    ) -> CGFloat {
        if case .key(.history) = item.action {
            let width = measure(item.label) + toolbarMenuChevronWidth
            return max(keyWidth, ceil(width) + toolbarLabelPadding * 2)
        }
        if case .key(let key) = item.action, item.label == key.toolbarTitle { return keyWidth }
        let widest = measure(String(repeating: "0", count: toolbarLabelMaxCharacters))
        var labelWidth = min(measure(item.label), widest)
        if case .menu = item.action { labelWidth += toolbarMenuChevronWidth }
        return max(keyWidth, ceil(labelWidth) + toolbarLabelPadding * 2)
    }

    /// What VoiceOver calls an item: a key by its name, whatever tmux labels it, anything else by its label.
    static func toolbarItemAccessibilityLabel(_ item: InputSurfaceItem) -> String {
        if case .key(let key) = item.action { return key.settingsTitle }
        return item.label
    }

    /// What VoiceOver says an item does, on the toolbar or the composer row.
    static func toolbarItemAccessibilityHint(_ item: InputSurfaceItem) -> String {
        switch item.action {
        case .key(let key):
            if key == .history {
                return "Lists this pane's recent shell commands, to put one at the prompt without running it."
            }
            if key.modifier != nil {
                return "Arms \(key.settingsTitle) for the next terminal input."
            }
            return "Sends \(key.settingsTitle) to the terminal."
        case .alias(let alias):
            if let hint = alias.hint { return hint }
            switch alias.action {
            case .send: return "Sends \(item.label) to the terminal."
            case .insert: return "Puts \(item.label) in the composer."
            }
        case .shortcut(let shortcut):
            return shortcut.hint ?? "Runs the shortcut \(item.label)."
        case .menu(let menu):
            let count = menu.entries.filter { $0 != .divider }.count
            return count == 1 ? "Opens a menu of 1 alias." : "Opens a menu of \(count) aliases."
        }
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
/// A part of the top row that opens the navigation menu.
enum GhosttyLocationTitlePart: Equatable {
    case session
    case window
    case pane
    case menu
}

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
    /// The toolbar's keys, aliases and shortcuts, in order.
    let toolbarItems: [InputSurfaceItem]
    /// The key page on show; the key group swipes between pages when there is more than one.
    @Binding var toolbarKeyPage: Int
    /// Whether the terminal is in front: Home only fades a terminal out, so the toolbar stays in place behind it.
    let isOnScreen: Bool
    let topLevelNoun: GhosttyTopLevelNoun
    let selectedWindowIndex: Int?
    let windowCount: Int
    let paneCount: Int
    let isComposerPresented: Bool
    /// "session › window › pane", which the top row's title shows.
    let location: TerminalLocationTitle
    /// The part whose menu is open, tinted while it shows; nil with the menu closed.
    var openTitlePart: GhosttyLocationTitlePart? = nil
    let onShowNavigation: () -> Void
    /// Opens the menu on the windows, from the window segment.
    var onShowWindows: (() -> Void)? = nil
    /// Opens the menu on the current window's panes, from the pane segment; nil leaves the segment a label.
    let onShowPanes: (() -> Void)?
    /// Opens the menu on the server's sessions, from the session half of the title.
    let onShowSessions: () -> Void
    let onOpenComposer: () -> Void
    let onToggleKeyboard: () -> Void
    let onShowShortcuts: () -> Void
    /// Runs a tapped item: arms a modifier key, sends any other key or an alias, inserts an insert alias's text
    /// in the composer, or runs a shortcut.
    let onRunItem: (InputSurfaceItem) -> Bool
    let composerContent: () -> ComposerContent
    var allowsTerminalKeys = true
    /// The shell history key's menu: its source, and where a picked command goes. Nil without a tmux session.
    var shellHistory: (source: ShellHistorySource, onPick: (String) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Set once the first-time glide has played, or once a swipe has found the other pages without it.
    @AppStorage("terminal.toolbar.pagesGlideShown") private var pagesGlideShown = false
    /// The first-time glide's sideways shift, 0 at rest.
    @State private var glideOffset: CGFloat = 0

    /// UI tests run without the glide, which would move keys under their taps, unless a test asks for it.
    private static var playsFirstTimeGlide: Bool {
        let environment = VoiceMuxProcessEnvironment.current
        return environment["VOICEMUX_UI_TESTING"] != "1" || environment["VOICEMUX_UI_TEST_TOOLBAR_GLIDE"] == "1"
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

    /// Where the user is on the leading edge, and the button that opens the navigation menu on the trailing
    /// one, under a right thumb. Both open the same menu.
    private var topRow: some View {
        GhosttyLocationTitleBar(
            location: location,
            topLevelNoun: topLevelNoun,
            isInteractionLocked: isInteractionLocked,
            isCompact: isCompact,
            openTitlePart: openTitlePart,
            onShowNavigation: onShowNavigation,
            onShowWindows: onShowWindows,
            onShowPanes: onShowPanes,
            onShowSessions: onShowSessions
        )
        // The tab of every window: of the one on screen for the agent's actions on it, and of the others for its
        // approvals there.
        .environment(\.ghosttyLocationTitleMarksAgentAnchors, true)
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

    /// The keys at the leading edge, only as wide as they are, and the orb, composer and keyboard buttons at the
    /// trailing one; keys too many to fit fill the room between and page. The navigation is in the top row.
    private var standardSelectorRow: some View {
        HStack(spacing: isCompact ? 6 : 10) {
            terminalKeyControls
            Spacer(minLength: 0)
            inputControls
        }
        .frame(maxWidth: .infinity)
    }

    private var composerSelectorRow: some View {
        composerContent()
            .frame(maxWidth: .infinity)
            .transition(.opacity)
    }

    @ViewBuilder
    private var terminalKeyControls: some View {
        let pages = displayedKeyPages
        if pages.count == 1 {
            controlGroup(horizontalPadding: 0) {
                keyPage(pages[0])
                    .frame(maxWidth: keyGroupNaturalWidth)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { updateKeyAreaWidth($0) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("terminal.toolbar-key-group")
        } else {
            // The dots are part of the group's content, under the keys in its bottom padding: drawn outside the
            // glass, the glass container leaves them out.
            controlGroup(horizontalPadding: 0) {
                pagedKeys(pages)
                    .frame(maxWidth: keyGroupNaturalWidth)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { updateKeyAreaWidth($0) }
                    // While a key on the page on show is armed the dots step aside, so its disc has the room.
                    .overlay(alignment: .bottom) {
                        keyPageDots(pages)
                            // The keys reach to the group's edge, taking its padding as their own.
                            .offset(y: GhosttyKeyboardChromeSizing.pageDotsOffset
                                - GhosttyKeyboardChromeSizing.controlGroupVerticalPadding)
                            .opacity(shownPageHoldsArmedKey(pages) ? 0 : 1)
                            .animation(.easeOut(duration: 0.15), value: armedModifiers)
                    }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("terminal.toolbar-key-group")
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

    /// Each toolbar item's width: keys at their fixed width, text labels as wide as they need.
    private var toolbarItemWidths: [CGFloat] {
        let keyWidth = toolbarKeyWidth
        let font = VoiceMuxFont.uiFixed(GhosttyKeyboardChromeSizing.keyLabelFontSize, weight: .semibold)
        let measure: (String) -> CGFloat = { ($0 as NSString).size(withAttributes: [.font: font]).width }
        return toolbarItems.map {
            GhosttyKeyboardChromeSizing.toolbarItemWidth($0, keyWidth: keyWidth, measure: measure)
        }
    }

    /// The key group's widest: as wide as its keys when they fit, so the glass hugs them; narrower, they page.
    private var keyGroupNaturalWidth: CGFloat {
        GhosttyKeyboardChromeSizing.keyGroupNaturalWidth(
            itemWidths: toolbarItemWidths, spacing: keySpacing, padding: groupPadding
        )
    }

    /// The toolbar's items in their order, regrouped into as many as the group's width holds.
    private var displayedKeyPages: [DisplayedKeyPage] {
        let widths = toolbarItemWidths
        let width = keyAreaWidth > 0 ? keyAreaWidth - groupPadding * 2 : 0
        return GhosttyKeyboardChromeSizing.toolbarPages(itemWidths: widths, width: width, spacing: keySpacing)
            .map { range in
                DisplayedKeyPage(start: range.lowerBound, values: Array(zip(toolbarItems[range], widths[range])))
            }
    }

    private var toolbarKeyWidth: CGFloat {
        isCompact ? GhosttyKeyboardChromeSizing.compactToolbarKeyWidth : GhosttyKeyboardChromeSizing.toolbarKeyWidth
    }

    private func shownPageIndex(_ pages: [DisplayedKeyPage]) -> Int {
        min(max(toolbarKeyPage, 0), pages.count - 1)
    }

    private func shownPageHoldsArmedKey(_ pages: [DisplayedKeyPage]) -> Bool {
        pages[shownPageIndex(pages)].values.contains { isArmed($0.item) }
    }

    /// A modifier key is armed while its modifier is: a key tmux lists twice shows armed in both places.
    private func isArmed(_ item: InputSurfaceItem) -> Bool {
        guard case .key(let key) = item.action else { return false }
        return key.modifier.map(armedModifiers.contains) ?? false
    }

    /// One page's keys. The first key of every page opens Shortcuts when held, so that stays one place
    /// whichever page is on show.
    /// Each key takes touches over half the gap to its neighbours and, at the page's ends, the group's padding,
    /// which the page holds itself, with whatever room the page has beyond its keys.
    private func keyPage(_ page: DisplayedKeyPage) -> some View {
        let widths = page.values.map(\.width)
        let keysWidth = widths.reduce(0, +) + keySpacing * CGFloat(max(0, widths.count - 1))
        let room = keyAreaWidth > 0 ? max(0, (keyAreaWidth - groupPadding * 2 - keysWidth) / 2).rounded(.down) : 0
        let insets = GhosttyKeyboardChromeSizing.touchInsets(
            widths: widths, spacing: keySpacing, edge: groupPadding + room
        )
        return HStack(spacing: 0) {
            ForEach(Array(page.values.enumerated()), id: \.offset) { slot, entry in
                let item = entry.item
                let isArmed = isArmed(item)
                if case .key(.history) = item.action, let shellHistory {
                    ShellHistoryMenuButton(
                        item: item,
                        cache: shellHistory.source.cache,
                        pane: shellHistory.source.focusedPane(),
                        serverName: shellHistory.source.serverName,
                        accessibilityIdentifier: "terminal.toolbar-key.\(page.start + slot)",
                        accessibilityHint: GhosttyKeyboardChromeSizing.toolbarItemAccessibilityHint(item),
                        width: entry.width,
                        touchInsets: insets[slot],
                        isEnabled: areTerminalKeysUsable,
                        onShowShortcuts: slot == 0 ? onShowShortcuts : nil,
                        onPick: shellHistory.onPick
                    )
                } else if case .menu(let menu) = item.action {
                    InputSurfaceMenuButton(
                        item: item,
                        menu: menu,
                        accessibilityIdentifier: "terminal.toolbar-key.\(page.start + slot)",
                        accessibilityHint: GhosttyKeyboardChromeSizing.toolbarItemAccessibilityHint(item),
                        width: entry.width,
                        touchInsets: insets[slot],
                        isEnabled: areTerminalKeysUsable,
                        onShowShortcuts: slot == 0 ? onShowShortcuts : nil,
                        onRunItem: onRunItem
                    )
                } else {
                    accessoryKey(
                        title: item.label,
                        accessibilityLabel: GhosttyKeyboardChromeSizing.toolbarItemAccessibilityLabel(item),
                        accessibilityHint: GhosttyKeyboardChromeSizing.toolbarItemAccessibilityHint(item),
                        accessibilityIdentifier: "terminal.toolbar-key.\(page.start + slot)",
                        accessibilityValue: isArmed ? "Armed" : nil,
                        width: entry.width,
                        touchInsets: insets[slot],
                        isArmed: isArmed,
                        onLongPress: slot == 0 ? onShowShortcuts : nil
                    ) {
                        onRunItem(item)
                    }
                }
            }
        }
        .ghosttyTouchOverflow(GhosttyTouchInsets.overflow(insets, edge: groupPadding + room))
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

    /// A page of keys, with the group's padding either side: the key group's measured width, or three keys'
    /// width before it is measured.
    private var keyPageWidth: CGFloat {
        keyAreaWidth > 0 ? keyAreaWidth : toolbarKeyWidth * 3 + keySpacing * 2 + groupPadding * 2
    }

    /// A control group's padding either side of its controls, which their touch areas take.
    private var groupPadding: CGFloat {
        isCompact ? 3 : 5
    }

    /// The agent's orb (while its bar is swiped away), the composer and the keyboard, each taking touches over
    /// the group's gaps and padding.
    private var inputControls: some View {
        controlGroup(horizontalPadding: 0) {
            AgentToolbarLaunchSlotReader { agent in
                let insets = GhosttyKeyboardChromeSizing.touchInsets(
                    widths: Array(repeating: dockButtonWidth, count: agent == nil ? 2 : 3),
                    spacing: dockSpacing, edge: groupPadding
                )
                HStack(spacing: 0) {
                    // The agent's orb, where Home was; Home is the top row's ✕.
                    if let agent {
                        AgentLaunchButton(
                            agent: agent, width: dockButtonWidth, height: GhosttyKeyboardChromeSizing.dockButtonHeight,
                            touchInsets: insets[0]
                        )
                    }
                    composerButton(touchInsets: insets[insets.count - 2])
                    keyboardToggleButton(touchInsets: insets[insets.count - 1])
                }
                .ghosttyTouchOverflow(GhosttyTouchInsets.overflow(insets, edge: groupPadding))
            }
        }
    }

    private var dockSpacing: CGFloat {
        isCompact ? 1 : 2
    }

    private func composerButton(touchInsets: GhosttyTouchInsets) -> some View {
        GhosttyKeyboardChromeDockButton(
            systemName: "square.and.pencil",
            badge: nil,
            width: dockButtonWidth,
            height: GhosttyKeyboardChromeSizing.dockButtonHeight,
            accessibilityLabel: "Open composer",
            accessibilityHint: "Prepare an editable message before sending it to the terminal.",
            accessibilityIdentifier: "terminal.composer.toggle",
            isEnabled: !isInteractionLocked,
            verticalTouchPadding: GhosttyKeyboardChromeSizing.controlGroupVerticalPadding,
            touchInsets: touchInsets,
            action: onOpenComposer
        )
    }

    /// The icon shows what a tap does, using iOS's own hide-keyboard symbol while the keyboard is up. The active fill
    /// stays with armed keys such as Control, so an open keyboard doesn't light the toolbar.
    private func keyboardToggleButton(touchInsets: GhosttyTouchInsets) -> some View {
        GhosttyKeyboardChromeDockButton(
            systemName: keyboardMode == .hidden ? "keyboard" : "keyboard.chevron.compact.down",
            badge: nil,
            width: dockButtonWidth,
            height: GhosttyKeyboardChromeSizing.dockButtonHeight,
            accessibilityLabel: keyboardMode == .hidden ? "Show keyboard controls" : "Hide keyboard controls",
            accessibilityHint: nil,
            accessibilityIdentifier: "terminal.keyboard",
            isEnabled: isEnabled,
            verticalTouchPadding: GhosttyKeyboardChromeSizing.controlGroupVerticalPadding,
            touchInsets: touchInsets,
            action: {
                #if DEBUG
                // The scroll soak counts what the keyboard does to the picture as the user's (it can go to the bottom
                // before the keyboard's own notification comes).
                GhosttyScrollFrameProbe.shared.noteUserAction()
                #endif
                onToggleKeyboard()
            }
        )
    }

    /// A glass group of controls. Its vertical padding is its controls' own, so each takes touches over the
    /// group's full height; content without it is centred in that height.
    private func controlGroup<Content: View>(
        horizontalPadding: CGFloat? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .padding(.horizontal, horizontalPadding ?? groupPadding)
            .frame(minHeight: GhosttyKeyboardChromeSizing.baselineHeight)
            .ghosttyToolbarGroupSurface()
    }

    private func accessoryKey(
        title: String,
        accessibilityLabel: String,
        accessibilityHint: String? = nil,
        accessibilityIdentifier: String,
        accessibilityValue: String? = nil,
        width: CGFloat,
        touchInsets: GhosttyTouchInsets = .zero,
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
            width: width,
            height: GhosttyKeyboardChromeSizing.dockButtonHeight,
            touchInsets: touchInsets,
            isArmed: isArmed,
            isEnabled: areTerminalKeysUsable,
            onLongPress: onLongPress,
            action: action
        )
    }

    private var dockButtonWidth: CGFloat {
        isCompact
            ? GhosttyKeyboardChromeSizing.compactDockButtonWidth
            : GhosttyKeyboardChromeSizing.dockButtonWidth
    }

}

struct GhosttyKeyboardChromeDockButton: View {
    let systemName: String
    let badge: String?
    let width: CGFloat
    let height: CGFloat
    let accessibilityLabel: String
    var accessibilityValue: String?
    let accessibilityHint: String?
    let accessibilityIdentifier: String
    let isEnabled: Bool
    /// Room above and below the button, in a group, that takes its touches: the group's padding, which the
    /// button supplies itself so its target is the group's full height.
    var verticalTouchPadding: CGFloat = 0
    /// Room either side that takes its touches: the group's gaps and padding.
    var touchInsets: GhosttyTouchInsets = .zero
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                ZStack {
                    Image(systemName: systemName)
                        .font(.system(size: 16.5, weight: .semibold))
                        .symbolRenderingMode(.monochrome)
                        .contentTransition(.symbolEffect(.replace))
                }
                .compositingGroup()

                if let badge {
                    dockBadge(badge)
                }
            }
        }
        .buttonStyle(GhosttyChromeDockButtonStyle(
            isEnabled: isEnabled,
            width: width,
            height: height,
            verticalTouchPadding: verticalTouchPadding,
            touchInsets: touchInsets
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
            .font(VoiceMuxFont.fixed(8, weight: .semibold)).monospacedDigit()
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

struct GhosttyKeyboardKeyButton: View {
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
    /// Room either side that takes its touches: the gaps to its neighbours and the group's padding.
    var touchInsets: GhosttyTouchInsets = .zero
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
            .font(VoiceMuxFont.fixed(fontSize, weight: .semibold))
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
            // The key group's padding, which the key supplies itself so its target is the group's full height.
            .padding(.vertical, GhosttyKeyboardChromeSizing.controlGroupVerticalPadding)
            .padding(.leading, touchInsets.leading)
            .padding(.trailing, touchInsets.trailing)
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
    let verticalTouchPadding: CGFloat
    let touchInsets: GhosttyTouchInsets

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
                .padding(.vertical, verticalTouchPadding)
                .padding(.leading, touchInsets.leading)
                .padding(.trailing, touchInsets.trailing)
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
                // The hairline is the glass's content, under the glass effect, so it grows with the glass while
                // interactive glass is pressed. Drawn over the glass it stayed at the resting size, a second
                // outline inside the grown edge.
                .overlay {
                    shape.strokeBorder(
                        GhosttyPhoneChromePalette.toolbarGlassStroke,
                        lineWidth: 0.75
                    )
                }
                .glassEffect(
                    .regular
                        .tint(GhosttyPhoneChromePalette.toolbarGlassTint)
                        .interactive(isInteractive),
                    in: shape
                )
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

extension View {
    /// Interactive glass takes only touches inside its capsule, which left the outer corners of the end
    /// buttons dead; the whole group's rectangle answers instead.
    func ghosttyToolbarGroupSurface() -> some View {
        ghosttyChromeGlass(in: Capsule(), isInteractive: true)
            .contentShape(Rectangle())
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
        voicemuxAppTheme(theme)
    }
}

/// One page of the toolbar's items as shown, each with its width; `start` numbers its items across pages.
private struct DisplayedKeyPage {
    let start: Int
    let values: [(item: InputSurfaceItem, width: CGFloat)]
}

private extension View {
    /// The open part of the title takes the theme's accent; a closed one keeps its line's own color.
    @ViewBuilder
    func titlePartOpen(_ isOpen: Bool) -> some View {
        if isOpen { foregroundStyle(VoiceMuxAccent.fill) } else { self }
    }
}

/// "session › window › pane" on the leading edge, each part opening the navigation menu at its level, and the
/// button that opens the menu on the trailing edge: the terminal's top row, and the top of the agent's voice
/// screen over a terminal. `identifierPrefix` keeps the two hosts' identifiers apart ("terminal", "agent.voice").
struct GhosttyLocationTitleBar: View {
    let location: TerminalLocationTitle
    let topLevelNoun: GhosttyTopLevelNoun
    var isInteractionLocked = false
    var isCompact = false
    /// The part whose menu is open, tinted while it shows; nil with the menu closed.
    var openTitlePart: GhosttyLocationTitlePart? = nil
    var identifierPrefix = "terminal"
    let onShowNavigation: () -> Void
    /// Opens the menu on the windows, from the window segment.
    var onShowWindows: (() -> Void)? = nil
    /// Opens the menu on the current window's panes, from the pane segment; nil leaves the segment a label.
    let onShowPanes: (() -> Void)?
    /// Opens the menu on the server's sessions, from the session half of the title.
    let onShowSessions: () -> Void

    /// What the agent's highlights call the tab of the window on screen.
    @Environment(\.agentShownWindowKey) private var agentShownWindowKey
    /// Whether this is the terminal's own row, whose menu button the agent's highlights anchor to.
    @Environment(\.ghosttyLocationTitleMarksAgentAnchors) private var marksAgentAnchors
    /// The row's width, measured, for fitting the location title.
    @State private var topRowWidth: CGFloat = 0

    /// Where the user is on the leading edge, and the button that opens the navigation menu on the trailing
    /// one, under a right thumb. Both open the same menu.
    var body: some View {
        let row = HStack(spacing: topRowSpacing) {
            locationTitleButton
            Spacer(minLength: 0)
            navigationMenuButton
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { topRowWidth = $0 }
        // No GlassEffectContainer: it dims each group's hairline, and the dock above draws its own at full strength.
        return row
    }

    private var topRowSpacing: CGFloat { isCompact ? 6 : 10 }
    private static var titleHorizontalPadding: CGFloat { 16 }
    private static var titleSeparator: String { " › " }

    /// The room the title's text has: it may grow until it meets the menu button.
    private var titleTextWidth: CGFloat {
        let diameter = GhosttyKeyboardChromeSizing.dockButtonHeight + GhosttyKeyboardChromeSizing.controlGroupVerticalPadding * 2
        return max(0, topRowWidth - topRowSpacing - diameter - Self.titleHorizontalPadding * 2)
    }

    /// The title's fonts, no larger than the system's at the extra large text size. Its capsule keeps the
    /// dock buttons' height, so larger text, whether from Dynamic Type or a large terminal font that the app's
    /// text follows, would spill out of it.
    private static func titleUIFont(_ style: UIFont.TextStyle, weight: UIFont.Weight) -> UIFont {
        let font = VoiceMuxFont.uiFont(style, weight: weight)
        let largest = UIFont.preferredFont(
            forTextStyle: style,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .extraLarge)
        ).pointSize
        return font.pointSize > largest ? font.withSize(largest) : font
    }

    private static func measure(_ font: UIFont) -> (String) -> CGFloat {
        { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) }
    }

    /// "session › window › pane": where the user is, as the title of a menu. The session opens the menu on
    /// the sessions, the window on the windows, the pane on the window's panes. When the row runs short the
    /// session gives way first, then the window, then the pane; past their shortest (three letters around a "…", six for the pane) the pane takes a line of
    /// its own over "session › window".
    private var locationTitleButton: some View {
        let height = GhosttyKeyboardChromeSizing.dockButtonHeight + GhosttyKeyboardChromeSizing.controlGroupVerticalPadding * 2
        let titleFont = Self.titleUIFont(.subheadline, weight: .semibold)
        // Until the row is measured, the whole title on one line.
        let fit: TerminalLocationTitle.Fit = topRowWidth == 0
            ? .oneLine(session: location.session, window: location.window, pane: location.pane)
            : location.fit(in: titleTextWidth, separator: Self.titleSeparator, measure: Self.measure(titleFont))
        return Group {
            switch fit {
            case let .oneLine(session, window, pane):
                oneLineTitle(session: session, window: window, pane: pane)
            case .twoLines:
                twoLineTitle(titleFont: titleFont)
            }
        }
        .lineLimit(1)
        .frame(height: height)
        .foregroundStyle(.primary)
        .buttonStyle(.plain)
        // A toolbar button like the stack across from it, so it reads as something to tap.
        .ghosttyChromeGlass(in: Capsule(), isInteractive: true)
        .disabled(isInteractionLocked)
    }

    private func oneLineTitle(session: String, window: String?, pane: String?) -> some View {
        HStack(spacing: 0) {
            sessionButton(session)
                .padding(.leading, Self.titleHorizontalPadding)
                .padding(.trailing, window == nil ? Self.titleHorizontalPadding : 0)
                .layoutPriority(0)
            if let window {
                windowButton(Self.titleSeparator + window)
                    .padding(.trailing, pane == nil ? Self.titleHorizontalPadding : 0)
                    .layoutPriority(1)
            }
            if let pane {
                paneSegment(Self.titleSeparator + pane)
                    .padding(.trailing, Self.titleHorizontalPadding)
                    .layoutPriority(2)
            }
        }
        .font(Font(Self.titleUIFont(.subheadline, weight: .semibold)))
    }

    /// The pane (or, without one, the window) on top, and "session › window" (or the session) under it.
    private func twoLineTitle(titleFont: UIFont) -> some View {
        let width = titleTextWidth
        let top = location.pane ?? location.window ?? location.session
        let topShown = TerminalLocationTitle.shortened(
            top, toFit: width, keeping: 6, measure: Self.measure(titleFont)
        )
        let subtitleFont = Self.titleUIFont(.caption2, weight: .medium)
        let subtitle = TerminalLocationTitle(
            session: location.session, window: location.pane == nil ? nil : location.window, pane: nil
        )
        var subSession = subtitle.session
        var subWindow = subtitle.window
        if case let .oneLine(session, window, _) = subtitle.fit(
            in: width, separator: Self.titleSeparator, measure: Self.measure(subtitleFont)
        ) {
            subSession = session
            subWindow = window
        }
        return VStack(alignment: .leading, spacing: 1) {
            Group {
                if location.pane != nil {
                    paneSegment(topShown)
                } else if location.window != nil {
                    windowButton(topShown)
                } else {
                    sessionButton(topShown)
                }
            }
            .font(Font(titleFont))
            HStack(spacing: 0) {
                if location.pane != nil || location.window != nil {
                    sessionButton(subSession)
                }
                if let subWindow {
                    Text(Self.titleSeparator)
                    windowButton(subWindow)
                }
            }
            .font(Font(subtitleFont))
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, Self.titleHorizontalPadding)
    }

    private func sessionButton(_ text: String) -> some View {
        Button(action: onShowSessions) {
            Text(text).frame(maxHeight: .infinity).contentShape(Rectangle())
                .titlePartOpen(openTitlePart == .session)
        }
        .accessibilityLabel(location.session)
        .accessibilityHint("Open the sessions menu.")
        .accessibilityIdentifier("\(identifierPrefix).navigation.title.session")
    }

    private func windowButton(_ text: String) -> some View {
        Button(action: location.window == nil ? onShowSessions : (onShowWindows ?? onShowNavigation)) {
            Text(text).frame(maxHeight: .infinity).contentShape(Rectangle())
                .titlePartOpen(openTitlePart == .window)
        }
        .accessibilityLabel(location.window ?? location.session)
        .accessibilityHint("Open the \(topLevelNoun.plural.lowercased()) menu.")
        .accessibilityIdentifier("\(identifierPrefix).navigation.title")
    }

    @ViewBuilder
    private func paneSegment(_ text: String) -> some View {
        let label = Text(text).frame(maxHeight: .infinity).contentShape(Rectangle())
            .titlePartOpen(openTitlePart == .pane)
        if let onShowPanes, let pane = location.pane {
            Button(action: onShowPanes) { label }
                .accessibilityLabel(pane)
                .accessibilityHint("Open the panes menu.")
                .accessibilityIdentifier("\(identifierPrefix).navigation.title.pane")
        } else {
            label
        }
    }

    /// The stack that opens the menu.
    private var navigationMenuButton: some View {
        let diameter = GhosttyKeyboardChromeSizing.dockButtonHeight + GhosttyKeyboardChromeSizing.controlGroupVerticalPadding * 2
        return GhosttyKeyboardChromeDockButton(
            systemName: "square.stack",
            badge: nil,
            width: diameter,
            height: diameter,
            accessibilityLabel: "Navigate",
            accessibilityHint: "Switch servers, sessions, \(topLevelNoun.plural.lowercased()) and panes.",
            accessibilityIdentifier: "\(identifierPrefix).navigation",
            isEnabled: !isInteractionLocked,
            action: onShowNavigation
        )
        .ghosttyChromeGlass(in: Circle(), isInteractive: true)
        .modifier(GhosttyNavigationAgentAnchors(isMarked: marksAgentAnchors, shownWindowKey: agentShownWindowKey))
    }
}

/// The terminal's own navigation button is where the agent's highlights point at windows; a copy of it elsewhere
/// (the agent's voice screen) isn't.
private struct GhosttyNavigationAgentAnchors: ViewModifier {
    let isMarked: Bool
    let shownWindowKey: String?

    func body(content: Content) -> some View {
        if isMarked {
            content
                // The tab of every window: of the one on screen for the agent's actions on it, and of the others
                // for its approvals there.
                .agentWindowFrame(shownWindowKey)
                .agentHighlightAnchor(AgentHighlightAnchorKey.windowsButton)
        } else {
            content
        }
    }
}

private struct GhosttyLocationTitleMarksAgentAnchorsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Whether a `GhosttyLocationTitleBar` is the terminal's own, whose menu button the agent's highlights anchor to.
    var ghosttyLocationTitleMarksAgentAnchors: Bool {
        get { self[GhosttyLocationTitleMarksAgentAnchorsKey.self] }
        set { self[GhosttyLocationTitleMarksAgentAnchorsKey.self] = newValue }
    }
}
