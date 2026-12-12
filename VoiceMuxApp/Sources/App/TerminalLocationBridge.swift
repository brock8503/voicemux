import Observation
import SwiftUI

/// The terminal screen on show, as the agent's sheet sees it: where the user is, and how to open the screen's
/// navigation menu. The sheet is presented from the root, outside the screen that owns the menu, so the
/// selected screen publishes these here and takes them back when it stops being shown.
@MainActor @Observable final class TerminalLocationBridge {
    /// Opens the screen's menu from a part of the title, at that part's level.
    typealias OpenMenu = (GhosttyLocationTitlePart) -> Void

    /// The screen's navigation menu, for the agent's sheet to show over itself instead of docking to reach the
    /// screen's own: the level each part of the title opens, and the menu at a level. Choosing a session, window
    /// or pane in it acts on the screen underneath.
    struct Menu {
        let level: (GhosttyLocationTitlePart) -> TerminalNavigationMenuLevel?
        /// The menu: its level, the most height it may take, the width it is shown in, whether it opens at the top
        /// of its level, and what closes it.
        let view: (Binding<TerminalNavigationMenuLevel>, CGFloat, CGFloat, Bool, @escaping () -> Void) -> AnyView
    }

    /// "session › window › pane" of the screen on show; nil without one (Home).
    private(set) var location: TerminalLocationTitle?
    /// Whether the pane part opens a menu (the backend has a pane overview).
    private(set) var opensPanes = false
    /// What the screen's backend calls a window, for the menu's hints.
    private(set) var topLevelNoun = GhosttyTopLevelNoun.window
    /// The agent's outline on the screen's windows button, which the voice screen draws on its copy of the
    /// button while it hides the screen's own (`AgentOutline.windowTab(in:)`); nil without one.
    private(set) var windowOutline: AgentOutline?
    @ObservationIgnored private var openMenuAction: OpenMenu?
    /// The screen's menu, to show in the agent's sheet; nil without a screen.
    @ObservationIgnored private(set) var menu: Menu?
    /// The screen that published, so a screen going away later doesn't clear a newer one's location.
    @ObservationIgnored private var owner: AnyHashable?

    var canOpenMenu: Bool { openMenuAction != nil }

    /// The screen `owner` is shown at `location`, with the agent's `windowOutline` on its windows button, and
    /// opens its menu with `openMenu`.
    func publish(
        owner: AnyHashable,
        location: TerminalLocationTitle,
        opensPanes: Bool,
        topLevelNoun: GhosttyTopLevelNoun = .window,
        menu: Menu? = nil,
        windowOutline: AgentOutline? = nil,
        openMenu: @escaping OpenMenu
    ) {
        self.owner = owner
        self.menu = menu
        if self.location != location { self.location = location }
        if self.opensPanes != opensPanes { self.opensPanes = opensPanes }
        if self.topLevelNoun != topLevelNoun { self.topLevelNoun = topLevelNoun }
        if self.windowOutline != windowOutline { self.windowOutline = windowOutline }
        openMenuAction = openMenu
    }

    /// The screen `owner` is no longer shown; a newer screen's location stays.
    func withdraw(owner: AnyHashable) {
        guard self.owner == owner else { return }
        self.owner = nil
        location = nil
        opensPanes = false
        windowOutline = nil
        openMenuAction = nil
        menu = nil
    }

    /// Opens the screen's menu from `part` once `afterDocking` has docked the agent: the menu is the screen's,
    /// and it can't show while the agent's sheet covers it. `afterDocking` is
    /// `AgentDrawerDocking.presentAfterDocking`.
    func openMenu(from part: GhosttyLocationTitlePart, afterDocking: (@escaping () -> Void) -> Void) {
        guard let openMenuAction else { return }
        afterDocking { openMenuAction(part) }
    }
}
