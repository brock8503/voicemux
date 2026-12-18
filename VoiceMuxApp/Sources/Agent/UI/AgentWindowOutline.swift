import SwiftUI

/// Where the agent's outline on the windows button goes (L199): on the terminal's own row while it shows, and on
/// the voice screen's copy while the voice screen hides it.
extension AgentOutline {
    /// The outlines the terminal draws while its top row shows at `topRowOpacity`: all of them, but none on the
    /// windows button while that row is hidden (under the voice screen, whose own row takes it, `windowTab(in:)`).
    /// Its chip sits above the button, so it would show above the sheet.
    static func onTerminal(_ outlines: [AgentOutline], topRowOpacity: Double) -> [AgentOutline] {
        topRowOpacity > 0 ? outlines : outlines.filter { $0.place != .windowTab }
    }

    /// The outline on the windows button, for the voice screen's copy of the terminal's top row. An action on the
    /// window on screen, which the terminal outlines whole, is outlined on the button there, as before: the voice
    /// screen covers the window.
    static func windowTab(in outlines: [AgentOutline]) -> AgentOutline? {
        if let tab = outlines.first(where: { $0.place == .windowTab }) { return tab }
        return outlines.first { $0.place == .shownWindow && $0.highlight.style == .action }
            .map { AgentOutline(place: .windowTab, highlight: $0.highlight) }
    }
}

/// The voice screen's copy of the terminal's top row, faded by `opacity` against the terminal's own as the sheet is
/// dragged (`AgentSheetChromeFade`). It carries the agent's outline on the windows button, which the terminal's row
/// can't show from under the sheet (`AgentOutline.onTerminal`), so the outline fades with this row.
struct AgentVoiceLocationRowChrome: ViewModifier {
    let opacity: Double
    /// The terminal's outline on its windows button (`TerminalLocationBridge.windowOutline`).
    let windowOutline: AgentOutline?

    func body(content: Content) -> some View {
        content
            .environment(\.ghosttyLocationTitleMarksAgentAnchors, true)
            .agentOutlineOverlay { [windowOutline] frames in
                AgentHighlightOverlay(
                    outlines: windowOutline.map { [$0] } ?? [],
                    anchors: { $0.anchor(panes: frames.panes, windows: frames.windows, others: frames.others) }
                )
            }
            .opacity(opacity)
            .allowsHitTesting(opacity > 0)
            .accessibilityHidden(opacity == 0)
    }
}
