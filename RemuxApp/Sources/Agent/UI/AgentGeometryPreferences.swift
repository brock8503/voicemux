import SwiftUI

/// The frames of the panes on screen that the agent's highlights outline, by tmux pane id (`%4`). Offered by
/// `AgentHighlightViewportAnchors`, which places them on the viewport's grid with the layout the panes take.
struct AgentPaneFramePreferenceKey: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// The frames of window tabs on screen, by window index as tmux shows it (`AgentHighlightModel.windowKey`).
/// The terminal's only tab is the windows button, the tab of the window on screen.
struct AgentWindowFramePreferenceKey: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

extension View {
    /// Offers this view's bounds as the frame of pane `id` (`%4`).
    func agentPaneFrame(_ id: String) -> some View {
        anchorPreference(key: AgentPaneFramePreferenceKey.self, value: .bounds) { [id: $0] }
    }

    /// Offers this view's bounds as the tab of the window `key` names, when there is one.
    func agentWindowFrame(_ key: String?) -> some View {
        anchorPreference(key: AgentWindowFramePreferenceKey.self, value: .bounds) { anchor in
            key.map { [$0: anchor] } ?? [:]
        }
    }
}

/// Every frame the agent's outlines can take, gathered from the keys that offer them so one overlay reads
/// them all.
struct AgentOutlineFrames: Equatable {
    /// `AgentPaneFramePreferenceKey`'s.
    var panes: [String: Anchor<CGRect>] = [:]
    /// `AgentWindowFramePreferenceKey`'s.
    var windows: [String: Anchor<CGRect>] = [:]
    /// `AgentHighlightAnchorKey`'s.
    var others: [String: Anchor<CGRect>] = [:]
}

private struct AgentOutlineFramesKey: PreferenceKey {
    static let defaultValue = AgentOutlineFrames()

    static func reduce(value: inout AgentOutlineFrames, nextValue: () -> AgentOutlineFrames) {
        let next = nextValue()
        value.panes.merge(next.panes) { _, new in new }
        value.windows.merge(next.windows) { _, new in new }
        value.others.merge(next.others) { _, new in new }
    }
}

extension View {
    /// Lays `overlay` over this view with the frames its panes, window tabs and other highlight targets offer.
    func agentOutlineOverlay<Overlay: View>(@ViewBuilder _ overlay: @escaping (AgentOutlineFrames) -> Overlay) -> some View {
        self
            .overlayPreferenceValue(AgentPaneFramePreferenceKey.self) { panes in
                Self.forward(AgentOutlineFrames(panes: panes))
            }
            .overlayPreferenceValue(AgentWindowFramePreferenceKey.self) { windows in
                Self.forward(AgentOutlineFrames(windows: windows))
            }
            .overlayPreferenceValue(AgentHighlightAnchorKey.self) { others in
                Self.forward(AgentOutlineFrames(others: others))
            }
            .overlayPreferenceValue(AgentOutlineFramesKey.self, overlay)
    }

    /// An empty overlay that hands `frames` on to the overlay above it. It takes no room, so nothing finds it
    /// over the terminal, VoiceOver and UI tests included.
    private static func forward(_ frames: AgentOutlineFrames) -> some View {
        Color.clear
            .frame(width: 0, height: 0)
            .preference(key: AgentOutlineFramesKey.self, value: frames)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
